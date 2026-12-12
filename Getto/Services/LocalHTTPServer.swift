import AppKit
import Foundation
import Network

/// Server HTTP lokal (127.0.0.1) sebagai jalur komunikasi ekstensi → aplikasi
/// yang tidak bergantung pada Native Messaging (yang absen di sebagian
/// environment Chromium) dan tidak memicu dialog "open with" seperti URL scheme.
///
/// - POST /add        {url, urls?, cookies?, referer?, profile?, filename?, fileSize?, priority?} → tambah unduhan
/// - POST /open-sheet {} → buka sheet Tambah Unduhan
/// - GET  /ping       → {ok, version} (tidak butuh token, untuk discovery)
/// - GET  /status?id= → status satu item (dipakai ekstensi sebelum membatalkan unduhan Chrome)
/// - POST /rotate-token → ganti token (butuh token lama)
/// - POST /cancel     {id} → batalkan item (dipakai ekstensi saat takeover gagal)
///
/// Keamanan:
/// - listener diikat HANYA ke 127.0.0.1 (bukan 0.0.0.0/::);
/// - token per-install wajib (`X-Getto-Token`) untuk request state-changing;
/// - `Origin: null` dan Origin asing ditolak; Origin harus sama persis dengan
///   ID ekstensi yang terdaftar. Native Host tidak mengirim Origin, jadi
///   untuk jalur itu token yang menjadi pembuktian identitas.
// Akses state internal (koneksi, rate limit, CORS) dilindungi `connectionLock`;
// listener/queue hanya diubah dari queue serial. NWConnection aman dipakai
// lintas thread untuk send/receive.
final class LocalHTTPServer: @unchecked Sendable {
    static let shared = LocalHTTPServer()
    static let port: UInt16 = 17842

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.getto.app.localhttp")

    /// Batasi koneksi konkuren dan waktu idle agar proses lokal lain tidak bisa
    /// melakukan resource exhaustion terhadap server ini.
    private let connectionLock = NSLock()
    private var liveConnections: Set<ObjectIdentifier> = []
    private var idleTimers: [ObjectIdentifier: DispatchWorkItem] = [:]
    private var requestTimes: [ObjectIdentifier: [Date]] = [:]
    /// Limit global lintas-koneksi: klien lokal bisa membuka koneksi baru untuk
    /// melewati limit per-koneksi, jadi hitung juga totalnya.
    private var globalRequestTimes: [Date] = []
    /// Origin yang sudah divalidasi untuk tiap koneksi (dipakai saat merespons,
    /// termasuk dari DispatchQueue.main.async).
    private var connectionCORS: [ObjectIdentifier: String] = [:]
    private static let maxConnections = 16
    private static let idleTimeout: TimeInterval = 10
    private static let maxRequestsPerWindow = 24
    private static let maxGlobalRequestsPerWindow = 120
    private static let rateWindow: TimeInterval = 10

    /// Alasan bind/listener gagal terakhir. Dipakai UI/diagnostik untuk
    /// membedakan "server tidak jalan" dari "server jalan tapi ditolak".
    private final class StartErrorState: @unchecked Sendable {
        let lock = NSLock()
        var value: String?
    }
    private static let startErrorState = StartErrorState()
    static var lastStartError: String? {
        get {
            startErrorState.lock.lock(); defer { startErrorState.lock.unlock() }
            return startErrorState.value
        }
        set {
            startErrorState.lock.lock()
            startErrorState.value = newValue
            startErrorState.lock.unlock()
        }
    }

    private let runningLock = NSLock()
    private var _isRunning = false

    private init() {}

    var isRunning: Bool {
        runningLock.lock(); defer { runningLock.unlock() }
        return _isRunning
    }

    private func setRunning(_ value: Bool) {
        runningLock.lock()
        _isRunning = value
        runningLock.unlock()
    }

    /// Versi aplikasi yang sebenarnya, bukan konstanta yang bisa basi.
    private static var appVersion: String {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // "0.0.0" sengaja: bila bundle rusak, ekstensi menampilkan peringatan
        // versi daripada mengira aplikasi terbaru.
        return trimmed.isEmpty ? "0.0.0" : trimmed
    }

    func start() {
        guard listener == nil else { return }
        Self.lastStartError = nil
        setRunning(false)
        do {
            let params = NWParameters.tcp
            // JANGAN allowLocalEndpointReuse: proses lokal lain bisa mengikat
            // port yang sama lebih dulu dan menerima X-Getto-Token dari ekstensi.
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
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    Self.lastStartError = nil
                    self?.setRunning(true)
                case .failed(let err):
                    let message = "\(err)"
                    Self.lastStartError = message
                    self?.setRunning(false)
                    // Lepas listener yang gagal. Tanpa ini `start()` berikutnya
                    // langsung `guard listener == nil` dan server mati sampai
                    // aplikasi di-restart (mis. port sempat dipakai proses lain).
                    self?.listener?.cancel()
                    self?.listener = nil
                    Logger.log("localhttp gagal bind/listen di 127.0.0.1:\(Self.port): \(message)")
                case .cancelled:
                    self?.setRunning(false)
                default:
                    break
                }
            }
            listener.start(queue: queue)
            self.listener = listener
            Logger.log("localhttp mulai di 127.0.0.1:\(Self.port)")
        } catch {
            let message = "\(error)"
            Self.lastStartError = message
            setRunning(false)
            Logger.log("localhttp start gagal di 127.0.0.1:\(Self.port): \(message)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        setRunning(false)
    }

    // MARK: - Koneksi

    /// Ambil slot koneksi. Kembalikan false bila kuota penuh.
    private func claimConnection(_ conn: NWConnection) -> Bool {
        connectionLock.lock()
        defer { connectionLock.unlock() }
        let key = ObjectIdentifier(conn)
        guard !liveConnections.contains(key), liveConnections.count < Self.maxConnections else { return false }
        liveConnections.insert(key)
        return true
    }

    /// Tandai koneksi selesai (idempoten) dan batalkan timer idle-nya.
    private func releaseConnection(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        connectionLock.lock()
        let existed = liveConnections.remove(key) != nil
        let timer = idleTimers.removeValue(forKey: key)
        requestTimes.removeValue(forKey: key)
        connectionCORS.removeValue(forKey: key)
        connectionLock.unlock()
        timer?.cancel()
        if existed { conn.cancel() }
    }

    private func armIdleTimer(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        connectionLock.lock()
        idleTimers[key]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.releaseConnection(conn)
        }
        idleTimers[key] = work
        connectionLock.unlock()
        queue.asyncAfter(deadline: .now() + Self.idleTimeout, execute: work)
    }

    private func handle(_ conn: NWConnection) {
        guard claimConnection(conn) else { conn.cancel(); return }
        armIdleTimer(conn)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.receiveRequest(conn, buffer: Data())
            case .cancelled, .failed:
                self?.releaseConnection(conn)
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func receiveRequest(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            var buf = buffer
            if let data = data, !data.isEmpty { buf.append(data) }
            if error != nil || buf.count > 1_048_576 + 8192 {
                self.releaseConnection(conn)
                return
            }
            guard let headerEnd = self.headerEnd(in: buf, from: max(0, buffer.count - 3)) else {
                if isComplete { self.releaseConnection(conn); return }
                self.receiveRequest(conn, buffer: buf)
                return
            }
            let headerData = buf[..<headerEnd]
            let bodyStart = buf.index(headerEnd, offsetBy: 4)
            let body = Data(buf[bodyStart...])
            guard let headerText = String(data: headerData, encoding: .utf8) else {
                self.releaseConnection(conn)
                return
            }
            let lines = headerText.components(separatedBy: "\r\n")
            let requestLine = lines.first ?? ""
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                let kv = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2 { headers[kv[0].lowercased()] = kv[1] }
            }
            // Parser ini hanya mendukung Content-Length. Menolak
            // Transfer-Encoding mencegah desync/request smuggling.
            if headers["transfer-encoding"] != nil {
                self.respond(conn, status: 400, json: ["ok": false, "message": "Transfer-Encoding tidak didukung"])
                return
            }
            let declared = Int(headers["content-length"] ?? "0") ?? 0
            guard declared >= 0 else { self.releaseConnection(conn); return }
            // Jangan potong diam-diam: body yang terpotong bisa membuat JSON
            // setengah valid diproses. Tolak saja bila melebihi batas.
            guard declared <= 1_048_576 else {
                self.respond(conn, status: 413, json: ["ok": false, "message": "Body terlalu besar"])
                return
            }
            let contentLength = declared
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
                self.releaseConnection(conn)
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

    /// Rate limit sederhana per koneksi: maksimal N request per jendela W detik.
    /// Koneksi yang menyalahi dibalas 429, bukan langsung memblokir serial queue.
    private func allowRequest(_ conn: NWConnection) -> Bool {
        connectionLock.lock()
        defer { connectionLock.unlock() }
        let key = ObjectIdentifier(conn)
        let now = Date()
        var times = (requestTimes[key] ?? []).filter { now.timeIntervalSince($0) < Self.rateWindow }
        guard times.count < Self.maxRequestsPerWindow else { return false }
        var global = globalRequestTimes.filter { now.timeIntervalSince($0) < Self.rateWindow }
        guard global.count < Self.maxGlobalRequestsPerWindow else { return false }
        times.append(now)
        requestTimes[key] = times
        global.append(now)
        globalRequestTimes = global
        return true
    }

    /// Host harus eksplisit loopback port kita. Request tanpa Host (HTTP/1.0)
    /// atau Host asing ditolak untuk semua endpoint selain discovery/preflight.
    private func hasValidHost(_ headers: [String: String]) -> Bool {
        guard let raw = headers["host"] else { return false }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "127.0.0.1:\(Self.port)"
    }

    /// Cari akhir header. `from` = offset awal pencarian; data yang sudah
    /// dipindai tidak dipindai ulang (dulu O(n²) untuk header besar).
    private func headerEnd(in buf: Data, from start: Int = 0) -> Data.Index? {
        let sep: [UInt8] = [13, 10, 13, 10]
        guard buf.count >= 4 else { return nil }
        let lower = max(0, min(start, buf.count - 4))
        for i in lower...(buf.count - 4) {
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

    /// Origin yang boleh membaca respons (ekstensi Chrome/Firefox kita).
    /// `nil` untuk origin lain → tanpa header CORS, browser memblokir pembacaan.
    /// Ini juga menutup fingerprinting `/ping` oleh situs web biasa.
    private func allowedOrigin(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let origin = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !origin.isEmpty, origin.lowercased() != "null" else { return nil }
        let normalized = origin.hasSuffix("/") ? String(origin.dropLast()) : origin
        if normalized.lowercased().hasPrefix("moz-extension://") {
            // Firefox memberi UUID internal acak per pemasangan, bukan ID
            // ekstensi, jadi tidak mungkin dicocokkan dengan ID Chrome.
            let uuid = String(normalized.dropFirst("moz-extension://".count))
            return UUID(uuidString: uuid) != nil ? normalized : nil
        }
        let id = NativeHostInstaller.savedExtensionID
        guard QueueManager.isValidExtensionID(id),
              normalized == "chrome-extension://\(id)" else { return nil }
        return normalized
    }

    private func isAuthorized(headers: [String: String], obj: [String: Any]) -> Bool {
        guard let provided = headers["x-getto-token"],
              sameToken(provided, GettoToken.current) else { return false }

        // Origin opsional (Native Host / curl lokal memakai token), tetapi
        // bila ada harus sah. `null` = dokumen opaque → selalu ditolak.
        if let rawOrigin = headers["origin"] {
            guard allowedOrigin(rawOrigin) != nil else { return false }
        }

        // `gettoEnabled` berasal dari chrome.storage dan ikut di payload.
        // UserDefaults sengaja TIDAK dipakai: nilainya bisa basi dan memblokir
        // semua request walau ekstensi mengirim flag true.
        if let flag = obj["gettoEnabled"] as? Bool, !flag { return false }
        return true
    }

    // MARK: - Dispatch

    private func dispatch(_ conn: NWConnection, requestLine: String, headers: [String: String], body: Data) {
        // Bungkus koneksi agar aman ditangkap closure @Sendable di main queue
        // (NWConnection sendiri dirancang untuk dipakai lintas thread).
        let connBox = UncheckedBox(conn)
        let parts = requestLine.split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]).uppercased() : ""
        let target = parts.count > 1 ? String(parts[1]) : "/"
        let path = target.split(separator: "?").first.map(String.init) ?? "/"
        let query = target.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        let queryItems = URLComponents(string: "?" + query)?.queryItems ?? []
        // Simpan origin yang sah per koneksi agar respons (termasuk yang dikirim
        // nanti dari main queue) membawa header CORS yang tepat.
        if let origin = allowedOrigin(headers["origin"]) {
            connectionLock.lock()
            connectionCORS[ObjectIdentifier(conn)] = origin
            connectionLock.unlock()
        }

        // CORS preflight dari popup berbasis fetch. Tidak mengubah state.
        if method == "OPTIONS" {
            var extra: [String: String] = [
                "Access-Control-Allow-Headers": "content-type, x-getto-token",
                "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
                "Access-Control-Max-Age": "600",
                "Vary": "Origin"
            ]
            // Refleksikan HANYA origin ekstensi kita. Origin asing tidak
            // mendapat header CORS sehingga preflight-nya gagal.
            if let origin = allowedOrigin(headers["origin"]) {
                extra["Access-Control-Allow-Origin"] = origin
            }
            self.respondRaw(conn, status: 204, body: Data(), extraHeaders: extra)
            return
        }

        // Pertahanan tambahan: batasi request per koneksi dan tolak Host asing.
        // Token + Origin tetap diperiksa seperti sebelumnya di bawah.
        // `/ping` juga melewati dua gerbang ini (dulu dijawab sebelum cek).
        guard self.allowRequest(conn) else {
            self.respond(conn, status: 429, json: ["ok": false, "message": "terlalu banyak permintaan"])
            return
        }
        guard self.hasValidHost(headers) else {
            Logger.log("localhttp: Host tidak sah ditolak")
            self.respond(conn, status: 403, json: ["ok": false, "message": "Host tidak sah"])
            return
        }

        if method == "GET", path == "/ping" {
            self.respond(conn, status: 200, json: [
                "ok": true, "version": Self.appVersion, "transport": "http"
            ])
            return
        }

        if method == "GET", path == "/status" {
            guard self.isAuthorized(headers: headers, obj: [:]) else {
                self.respond(conn, status: 403, json: ["ok": false, "message": "ditolak"])
                return
            }
            DispatchQueue.main.async {
                let items = QueueManager.shared.items
                if let idString = queryItems.first(where: { $0.name == "id" })?.value,
                   let id = UUID(uuidString: idString) {
                    // Status satu item: dipakai ekstensi untuk memastikan Getto
                    // benar-benar memegang berkas sebelum unduhan Chrome dibatalkan.
                    let item = items.first { $0.id == id }
                    ?? QueueManager.shared.history.first { $0.id == id }
                    let json: [String: Any] = [
                        "ok": item != nil,
                        "status": item?.status.rawValue ?? "missing",
                        "progress": item?.progress ?? 0,
                        "transport": "http"
                    ]
                    self.respond(connBox.value, status: item == nil ? 404 : 200, json: json)
                    return
                }
                let json: [String: Any] = [
                    "ok": true,
                    "active": items.filter { $0.status == .downloading }.count,
                    "queued": items.filter { $0.status == .queued || $0.status == .paused }.count,
                    "completed": items.filter { $0.status == .completed }.count,
                    "failed": items.filter { $0.status == .failed }.count,
                    "history": QueueManager.shared.history.count
                ]
                self.respond(connBox.value, status: 200, json: json)
            }
            return
        }
        guard method == "POST" else {
            self.respond(conn, status: 404, json: ["ok": false, "message": "tidak dikenal"])
            return
        }
        guard path == "/add" || path == "/open-sheet" || path == "/rotate-token" || path == "/cancel" else {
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
            // Ekstensi mengirim `urls: []` untuk satu link. Array KOSONG harus
            // dianggap "tidak ada", kalau tidak `url` tunggal hilang dan
            // /add membalas 400.
            let batch = obj["urls"] as? [String] ?? []
            let candidates = batch.isEmpty ? [obj["url"] as? String ?? ""] : batch
            let valid = candidates.filter { raw in
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return !t.isEmpty &&
                    (t.lowercased().hasPrefix("magnet:?") || URLRouter.isAllowedIncomingURL(t))
            }
            guard !valid.isEmpty else {
                self.respond(conn, status: 400, json: ["ok": false, "message": "Tidak ada URL http(s)/magnet yang sah"])
                return
            }
            let links = valid.joined(separator: "\n")
            let filename = obj["filename"] as? String
            let fileSize = (obj["fileSize"] as? NSNumber).map { Int64($0.int64Value) }
            let priority = (obj["priority"] as? NSNumber).map { $0.intValue }
            var outHeaders: [String: String] = [:]
            if let c = obj["cookies"] as? String, !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                outHeaders["Cookie"] = c
            }
            let referer = (obj["referrer"] as? String ?? obj["referer"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !referer.isEmpty { outHeaders["Referer"] = referer }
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
            // `accepted` HANYA berarti item masuk antrean. Ekstensi harus
            // mem-poll /status?id= sebelum membatalkan unduhan Chrome aslinya.
            // Kerja main-actor dijadwalkan, TIDAK ditunggu dengan semaphore di
            // queue serial — jika tidak, /ping dan koneksi lain macet sampai 3s.
            let outgoingHeaders = outHeaders
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // Metadata hanya diterapkan ke item BARU di dalam addLinks:
                // URL duplikat mengembalikan item lama yang mungkin sedang
                // berjalan, dan mengganti nama/path-nya akan merusak unduhan.
                let created = QueueManager.shared.addLinks(
                    links, headers: outgoingHeaders,
                    incomingFilename: filename, incomingFileSize: fileSize,
                    incomingPriority: priority)
                let createdIDs = created.map { $0.id }
                // Jangan log URL (bisa memuat token/query sensitif) atau header.
                Logger.log("localhttp /add diterima")
                self.respond(connBox.value, status: 200, json: [
                    "ok": true, "transport": "http", "accepted": true,
                    "id": createdIDs.first?.uuidString ?? "",
                    "ids": createdIDs.map { $0.uuidString },
                    "cookiesSent": !outgoingHeaders.isEmpty,
                    "count": createdIDs.count
                ])
            }
            return
        }
        if path == "/cancel" {
            // Dipakai ekstensi saat takeover dibatalkan: mencegah berkas yang
            // sama terunduh DUA kali (Chrome dipertahankan + Getto sudah mulai).
            let idString = (obj["id"] as? String)
                ?? queryItems.first(where: { $0.name == "id" })?.value
            guard let idString, let id = UUID(uuidString: idString) else {
                self.respond(conn, status: 400, json: ["ok": false, "message": "id tidak valid"])
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let queue = QueueManager.shared
                let target = queue.items.first { $0.id == id && $0.status != .completed }
                if let target {
                    queue.cancel([target], deleteFiles: false, preserveHistory: true)
                }
                self.respond(connBox.value, status: 200, json: [
                    "ok": target != nil, "transport": "http"
                ])
            }
            return
        }
        if path == "/rotate-token" {
            // Kembalikan token baru agar caller benar-benar bisa memakainya.
            let rotated = GettoToken.rotate()
            self.respond(conn, status: 200, json: [
                "ok": !rotated.isEmpty, "token": rotated, "transport": "http"
            ])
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
        respondRaw(conn, status: status, body: body, extraHeaders: ["Content-Type": "application/json"])
    }

    private func respondRaw(_ conn: NWConnection, status: Int, body: Data,
                            extraHeaders: [String: String]) {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 204: reason = "No Content"
        case 400: reason = "Bad Request"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 413: reason = "Payload Too Large"
        case 429: reason = "Too Many Requests"
        default: reason = "Error"
        }
        var headerText = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        for (key, value) in extraHeaders { headerText += "\(key): \(value)\r\n" }
        // CORS: hanya refleksikan origin ekstensi yang sudah divalidasi.
        // Jangan pernah `*` — itu membuat situs web mana pun bisa membaca
        // respons loopback (mis. fingerprinting /ping).
        if extraHeaders["Access-Control-Allow-Origin"] == nil {
            connectionLock.lock()
            let origin = connectionCORS[ObjectIdentifier(conn)]
            connectionLock.unlock()
            if let origin {
                headerText += "Access-Control-Allow-Origin: \(origin)\r\nVary: Origin\r\n"
            }
        }
        headerText += "\r\n"
        var out = Data(headerText.utf8)
        out.append(body)
        conn.send(content: out, completion: .contentProcessed { [weak self] _ in
            self?.releaseConnection(conn)
        })
    }
}
