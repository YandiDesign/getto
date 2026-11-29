import AppKit
import Foundation
import Security
import Darwin

/// Native Messaging host untuk ekstensi Chrome (Manifest V3).
/// Protokol: stdin/stdout dengan prefix panjang 4-byte little-endian (uint32) + JSON.
/// Pesan dari ekstensi: {"action":"hello"|"add"|"ping", ...}
/// Balasan: {"ok":true,...}; `hello` menyertakan token HTTP untuk ekstensi.
///
/// Binary ini dibundel di Contents/MacOS/GettoNativeHost dan didaftarkan lewat
/// manifest com.getto.host.json oleh NativeHostInstaller.
///
/// Validasi pemanggil dilakukan oleh browser lewat `allowed_origins` di manifest
/// (ID ekstensi stabil, sama dengan `key` di manifest.json):
/// `anjndmaheigemhmlojnfbjnllcddokdl`.

private let appVersion = "1.1.0"
private let localPort = 17842

/// Target GettoNativeHost hanya mengompilasi main.swift, jadi helper token
/// tidak bisa di-import. Jalur file dan algoritma SAMA dengan GettoToken.swift
/// di app — kedua proses membaca file yang identik.
private enum HostToken {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Getto/http-token")
    }

    /// Sama persis dengan GettoToken di app: lock inode yang sama supaya dua
    /// proses yang start bersamaan tidak menghasilkan token yang berbeda.
    static func readOrCreate() -> String {
        if let existing = read() { return existing }
        return withLockedFile { fd in
            if let existing = read() { return existing }
            let token = makeToken()
            write(token, to: fd)
            return token
        }
    }

    static func read() -> String? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count == 64, token.allSatisfy({ $0.isHexDigit }) else { return nil }
        return token
    }

    private static func withLockedFile<T>(_ body: (Int32) -> T) -> T {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                  withIntermediateDirectories: true)
        let fd = url.path.withCString { open($0, O_RDWR | O_CREAT, mode_t(0o600)) }
        guard fd >= 0 else { return body(-1) }
        flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN); close(fd) }
        return body(fd)
    }

    private static func write(_ token: String, to fd: Int32) {
        guard fd >= 0 else {
            try? token.write(to: url, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return
        }
        let bytes = Array(token.utf8)
        lseek(fd, 0, SEEK_SET)
        ftruncate(fd, 0)
        bytes.withUnsafeBytes { raw in
            var sent = 0
            while sent < bytes.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: sent), bytes.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
        fchmod(fd, mode_t(0o600))
    }

    private static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else {
            return (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

private enum Incoming {
    case message([String: Any])
    case eof
    case malformed
}

/// Pipe bisa mengembalikan lebih sedikit byte dari yang diminta — loop
/// sampai panjang terpenuhi. JSON rusak dilewatkan (skip), bukan menghentikan
/// host.
private func readMessage() -> Incoming {
    let stdin = FileHandle.standardInput
    let first = stdin.readData(ofLength: 4)
    guard !first.isEmpty else { return .eof }
    var lenData = first
    while lenData.count < 4 {
        let chunk = stdin.readData(ofLength: 4 - lenData.count)
        if chunk.isEmpty { return .eof }
        lenData.append(chunk)
    }
    let length = lenData.withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
    guard length > 0 && length < 10 * 1024 * 1024 else { return .malformed }

    var payload = Data()
    while payload.count < Int(length) {
        let chunk = stdin.readData(ofLength: Int(length) - payload.count)
        if chunk.isEmpty { return .eof }
        payload.append(chunk)
    }
    guard let obj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else {
        return .malformed
    }
    return .message(obj)
}

private func writeMessage(_ dict: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
    var len = UInt32(data.count).littleEndian
    let header = Data(bytes: &len, count: 4)
    FileHandle.standardOutput.write(header)
    FileHandle.standardOutput.write(data)
}

/// POST ke aplikasi yang sedang berjalan. Token dikirim di header, payload
/// lengkap (termasuk cookie/referer/profil) di body — tidak pernah di URL.
private func postAdd(_ payload: [String: Any]) -> [String: Any]? {
    guard let body = try? JSONSerialization.data(withJSONObject: payload),
          let endpoint = URL(string: "http://127.0.0.1:\(localPort)/add") else { return nil }
    var req = URLRequest(url: endpoint)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue(HostToken.readOrCreate(), forHTTPHeaderField: "X-Getto-Token")
    req.httpBody = body
    req.timeoutInterval = 3

    let sema = DispatchSemaphore(value: 0)
    var result: [String: Any]?
    let task = URLSession.shared.dataTask(with: req) { data, response, error in
        defer { sema.signal() }
        guard error == nil,
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let data = data,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              obj["ok"] as? Bool == true else { return }
        result = obj
    }
    task.resume()
    // Timeout menghindari native host menggantung selamanya.
    if sema.wait(timeout: .now() + 4) == .timedOut { task.cancel() }
    return result
}

/// Fallback terakhir: URL scheme dengan HANYA parameter `url` (tanpa cookie,
/// referer, profil — tidak boleh bocor ke LaunchServices/log sistem).
private func openScheme(_ urlString: String) -> [String: Any] {
    var comps = URLComponents(string: "getto://add")!
    comps.queryItems = [URLQueryItem(name: "url", value: urlString)]
    guard let url = comps.url else { return ["ok": false, "message": "URL tidak valid"] }
    let workspace = NSWorkspace.shared
    if let appURL = workspace.urlForApplication(withBundleIdentifier: "com.getto.app") {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        let sema = DispatchSemaphore(value: 0)
        var ok = false
        workspace.open([url], withApplicationAt: appURL, configuration: config) { _, error in
            ok = (error == nil)
            sema.signal()
        }
        if sema.wait(timeout: .now() + 5) == .timedOut {
            return ["ok": false, "message": "Getto tidak merespons"]
        }
        return ok
            ? ["ok": true, "message": "Dikirim ke Getto", "transport": "scheme"]
            : ["ok": false, "message": "Gagal membuka Getto"]
    }
    workspace.open(url)
    return ["ok": true, "message": "Dikirim ke Getto", "transport": "scheme"]
}

private func handleAdd(urlString: String, cookies: String?, referer: String?, profile: [String: Any]?) -> [String: Any] {
    let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return ["ok": false, "message": "URL kosong"] }

    var payload: [String: Any] = ["url": trimmed]
    if let c = cookies?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
        payload["cookies"] = c
    }
    if let r = referer?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
        payload["referer"] = r
    }
    if let profile = profile, !profile.isEmpty {
        payload["profile"] = profile
    }
    if let http = postAdd(payload) { return http }
    return openScheme(trimmed)
}

// Loop utama: baca pesan sampai EOF (Chrome menutup stdin saat extension di-unload).
loop: while true {
    switch readMessage() {
    case .eof:
        break loop
    case .malformed:
        // Pesan rusak dilewati; jangan sampai menghentikan host.
        continue
    case .message(let msg):
        let action = msg["action"] as? String ?? "add"
        if action == "ping" {
            writeMessage(["ok": true, "message": "pong", "version": appVersion])
            continue
        }
        if action == "hello" {
            // Ekstensi mengambil token di sini, lalu bisa POST langsung ke
            // http://127.0.0.1:17842 dengan header X-Getto-Token.
            writeMessage(["ok": true, "token": HostToken.readOrCreate(), "version": appVersion])
            continue
        }
        if action == "add" {
            let url = msg["url"] as? String ?? msg["pageUrl"] as? String ?? ""
            writeMessage(handleAdd(urlString: url,
                                   cookies: msg["cookies"] as? String,
                                   referer: msg["referer"] as? String,
                                   profile: msg["profile"] as? [String: Any]))
            continue
        }
        writeMessage(["ok": false, "message": "Aksi tidak dikenal: \(action)"])
    }
}
