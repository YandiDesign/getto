import AppKit
import Foundation
import Network

/// Server HTTP lokal (127.0.0.1) sebagai jalur komunikasi ekstensi → aplikasi
/// yang tidak bergantung pada Native Messaging (yang absen di sebagian
/// environment Chromium) dan tidak memicu dialog "open with" seperti URL scheme.
///
/// - POST /add        {url, cookies?, referer?, profile?, gettoEnabled?} → tambah unduhan
/// - POST /open-sheet {} → buka sheet Tambah Unduhan
/// - GET  /ping       → {ok, version} (tidak butuh token, untuk discovery)
///
/// Keamanan:
/// - listener diikat HANYA ke 127.0.0.1 (bukan 0.0.0.0/::);
/// - token per-install wajib (`X-Getto-Token`) untuk request state-changing;
/// - `Origin: null` dan Origin asing ditolak; Origin harus sama persis dengan
///   ID ekstensi yang terdaftar. Native Host tidak mengirim Origin, jadi
///   untuk jalur itu token yang menjadi pembuktian identitas.
final class LocalHTTPServer {
    static let shared = LocalHTTPServer()
    static let port: UInt16 = 17842

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.getto.app.localhttp")

    private init() {}

    var isRunning: Bool { listener != nil }

    func start() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            // Perbaikan P0: NWListener(using: .tcp, on:) binds SEMUA interface.
            // requiredLocalEndpoint memaksa loopback saja. Di Swift 5 API-nya
            // adalah NWEndpoint.hostPort (NWHostEndpoint hanya ada di ObjC).
            params.requiredLocalEndpoint = .hostPort(
                host: .ipv4(IPv4Address("127.0.0.1")!),
                port: NWEndpoint.Port(rawValue: Self.port)!
            )
            // Jangan pakai init(using:on:) — itu menimpa endpoint di atas.
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] conn in
                self?.handle(conn)
            }
            listener.stateUpdateHandler = { state in
                if case .failed(let err) = state {
                    Logger.log("localhttp gagal: \(err)")
                }
            }
            listener.start(queue: queue)
            self.listener = listener
            Logger.log("localhttp jalan di 127.0.0.1:\(Self.port)")
        } catch {
            Logger.log("localhttp start gagal: \(error)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: - Koneksi

    private func handle(_ conn: NWConnection) {
        conn.stateUpdateHandler = { [weak self] state in
            if case .ready = state { self?.receiveRequest(conn, buffer: Data()) }
        }
        conn.start(queue: queue)
    }

    private func receiveRequest(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            var buf = buffer
            if let data = data, !data.isEmpty { buf.append(data) }
            if error != nil || buf.count > 1_048_576 + 8192 {
                conn.cancel()
                return
            }
            guard let headerEnd = self.headerEnd(in: buf) else {
                if isComplete { conn.cancel(); return }
                self.receiveRequest(conn, buffer: buf)
                return
            }
            let headerData = buf[..<headerEnd]
            let bodyStart = buf.index(headerEnd, offsetBy: 4)
            let body = Data(buf[bodyStart...])
            guard let headerText = String(data: headerData, encoding: .utf8) else {
                conn.cancel()
                return
            }
            let lines = headerText.components(separatedBy: "\r\n")
            let requestLine = lines.first ?? ""
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                let kv = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2 { headers[kv[0].lowercased()] = kv[1] }
            }
            let declared = Int(headers["content-length"] ?? "0") ?? 0
            guard declared >= 0 else { conn.cancel(); return }
            let contentLength = min(declared, 1_048_576)
            if body.count < contentLength {
                // FIX: `remaining` harus sisa yang BELUM dibaca, bukan panjang
                // total. Jika tidak, byte yang sudah di-buffer dihitung dua kali
                // dan request dengan body pecah jadi macet/terpotong.
                self.receiveBody(conn, requestLine: requestLine, headers: headers,
                                 body: body, remaining: contentLength - body.count,
                                 expected: contentLength)
                return
            }
            self.dispatch(conn, requestLine: requestLine, headers: headers,
                          body: Data(body.prefix(contentLength)))
        }
    }

    private func receiveBody(_ conn: NWConnection, requestLine: String, headers: [String: String],
                             body: Data, remaining: Int, expected: Int) {
        if remaining <= 0 {
            self.dispatch(conn, requestLine: requestLine, headers: headers, body: Data(body.prefix(expected)))
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: min(65536, remaining)) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            var b = body
            if let data = data, !data.isEmpty { b.append(data) }
            if error != nil || b.count > 1_048_576 {
                conn.cancel()
                return
            }
            let left = remaining - (data?.count ?? 0)
            if left > 0 && !isComplete {
                self.receiveBody(conn, requestLine: requestLine, headers: headers,
                                 body: b, remaining: left, expected: expected)
            } else {
                self.dispatch(conn, requestLine: requestLine, headers: headers, body: Data(b.prefix(expected)))
            }
        }
    }

    private func headerEnd(in buf: Data) -> Data.Index? {
        let sep: [UInt8] = [13, 10, 13, 10]
        guard buf.count >= 4 else { return nil }
        for i in 0...(buf.count - 4) {
            if buf[i] == sep[0] && buf[i+1] == sep[1] && buf[i+2] == sep[2] && buf[i+3] == sep[3] {
                return buf.startIndex.advanced(by: i)
            }
        }
        return nil
    }

    // MARK: - Otorisasi

    /// Perbandingan token konstan-waktu (hindari timing oracle).
    private func sameToken(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff = 0
        for i in 0..<x.count { diff |= Int(x[i] ^ y[i]) }
        return diff == 0
    }

    private func isAuthorized(headers: [String: String], obj: [String: Any]) -> Bool {
        guard let provided = headers["x-getto-token"],
              sameToken(provided, GettoToken.current) else { return false }

        // Origin opsional (Native Host / curl lokal memakai token), tetapi
        // bila ada harus sah. `null` = dokumen opaque → selalu ditolak.
        if let rawOrigin = headers["origin"] {
            let origin = rawOrigin.trimmingCharacters(in: .whitespacesAndNewlines)
            if origin.lowercased() == "null" { return false }
            let normalized = origin.hasSuffix("/") ? String(origin.dropLast()) : origin
            let expected = "chrome-extension://\(NativeHostInstaller.savedExtensionID)"
            guard normalized == expected else { return false }
        }

        // `gettoEnabled` milik chrome.storage; bila ikut terkirim di payload,
        // hormati. UserDefaults dipakai sebagai cadangan bila tersedia.
        if let flag = obj["gettoEnabled"] as? Bool, !flag { return false }
        if let flag = UserDefaults.standard.object(forKey: "gettoEnabled") as? Bool, !flag { return false }
        return true
    }

    // MARK: - Dispatch

    private func dispatch(_ conn: NWConnection, requestLine: String, headers: [String: String], body: Data) {
        let parts = requestLine.split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]).uppercased() : ""
        let path = parts.count > 1 ? String(parts[1]).split(separator: "?").first.map(String.init) ?? "/" : "/"

        if method == "GET", path == "/ping" {
            self.respond(conn, status: 200, json: ["ok": true, "version": "1.0", "transport": "http"])
            return
        }
        if method == "GET", path == "/status" {
            guard self.isAuthorized(headers: headers, obj: [:]) else {
                self.respond(conn, status: 403, json: ["ok": false, "message": "ditolak"])
                return
            }
            DispatchQueue.main.async {
                let items = QueueManager.shared.items
                let json: [String: Any] = [
                    "ok": true,
                    "active": items.filter { $0.status == .downloading }.count,
                    "queued": items.filter { $0.status == .queued || $0.status == .paused }.count,
                    "completed": items.filter { $0.status == .completed }.count,
                    "failed": items.filter { $0.status == .failed }.count,
                    "history": QueueManager.shared.history.count
                ]
                self.respond(conn, status: 200, json: json)
            }
            return
        }
        guard method == "POST" else {
            self.respond(conn, status: 404, json: ["ok": false, "message": "tidak dikenal"])
            return
        }
        guard path == "/add" || path == "/open-sheet" else {
            self.respond(conn, status: 404, json: ["ok": false, "message": "tidak dikenal"])
            return
        }
        let obj = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:]
        guard self.isAuthorized(headers: headers, obj: obj) else {
            Logger.log("localhttp: request ditolak (token/origin/nonaktif)")
            self.respond(conn, status: 403, json: ["ok": false, "message": "ditolak"])
            return
        }

        if path == "/add" {
            let many = (obj["urls"] as? [String])?.filter {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } ?? []
            let single = obj["url"] as? String ?? ""
            let links = many.isEmpty ? single : many.joined(separator: "\n")
            guard !links.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.respond(conn, status: 400, json: ["ok": false, "message": "URL kosong"])
                return
            }
            var outHeaders: [String: String] = [:]
            if let c = obj["cookies"] as? String, !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                outHeaders["Cookie"] = c
            }
            if let r = obj["referer"] as? String, !r.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                outHeaders["Referer"] = r
            }
            // Profil browser asli (UA + client hint): cookie sesi situs hanya
            // sah bila UA-nya sama dengan browser yang menerbitkannya.
            // Allowlist header ada terpusat di QueueManager.addLinks.
            if let profile = obj["profile"] as? [String: Any] {
                if let ua = profile["userAgent"] as? String,
                   !ua.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    outHeaders["User-Agent"] = ua
                }
                if let acc = profile["accept"] as? String,
                   !acc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    outHeaders["Accept"] = acc
                }
                if let lang = profile["acceptLanguage"] as? String,
                   !lang.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    outHeaders["Accept-Language"] = lang
                }
                if let hints = profile["hints"] as? [String: String] {
                    for (k, v) in hints where !k.isEmpty && !v.isEmpty { outHeaders[k] = v }
                }
            }
            DispatchQueue.main.async {
                QueueManager.shared.addLinks(links, headers: outHeaders)
            }
            // Jangan log URL (bisa memuat token/query sensitif) atau nilai header.
            Logger.log("localhttp /add diterima")
            self.respond(conn, status: 200, json: ["ok": true, "transport": "http",
                                                   "cookiesSent": !outHeaders.isEmpty,
                                                   "count": max(1, many.count)])
            return
        }
        if path == "/open-sheet" {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                NotificationCenter.default.post(name: .gettoOpenAddSheet, object: nil)
            }
            self.respond(conn, status: 200, json: ["ok": true, "transport": "http"])
            return
        }
        self.respond(conn, status: 404, json: ["ok": false, "message": "tidak dikenal"])
    }

    private func respond(_ conn: NWConnection, status: Int, json: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        let text = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(text.utf8)
        out.append(body)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }
}
