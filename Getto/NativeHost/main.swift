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

/// Versi dibaca dari Info.plist aplikasi induk agar tidak pernah basi.
/// Native host dideploy di dalam Getto.app, jadi Bundle.main adalah app bundle.
private let appVersion: String = {
    let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? "0.0.0" : trimmed
}()
private let localPort = 17842

/// Target GettoNativeHost hanya mengompilasi main.swift, jadi helper token
/// tidak bisa di-import. Jalur file dan algoritma SAMA dengan GettoToken.swift
/// di app — kedua proses membaca file yang identik.
private enum HostToken {
    static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Getto/http-token")
    }

    /// Sama persis dengan GettoToken di app: lock inode yang sama supaya dua
    /// proses yang start bersamaan tidak menghasilkan token yang berbeda.
    static func readOrCreate() -> String {
        if let existing = read() { return existing }
        return withLockedFile { fd in
            if let existing = readLocked(fd) { return existing }
            let token = makeToken()
            write(token, to: fd)
            return token
        }
    }

    /// Baca dengan flock bersama, konsisten dengan rotate() di aplikasi.
    static func read() -> String? {
        withLockedFile(exclusive: false) { fd in readLocked(fd) }
    }

    private static func readLocked(_ fd: Int32) -> String? {
        guard fd >= 0 else { return nil }
        lseek(fd, 0, SEEK_SET)
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 256)
        let chunkSize = chunk.count
        while data.count <= 4096 {
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, chunkSize) }
            if n <= 0 { break }
            data.append(contentsOf: chunk[..<n])
        }
        guard let raw = String(data: data, encoding: .utf8) else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count == 64, token.allSatisfy({ $0.isHexDigit }) else { return nil }
        return token
    }

    private static func withLockedFile<T>(exclusive: Bool = true, _ body: (Int32) -> T) -> T {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                   withIntermediateDirectories: true)
        let flags: Int32 = exclusive ? (O_RDWR | O_CREAT) : O_RDWR
        let fd = url.path.withCString { open($0, flags, mode_t(0o600)) }
        guard fd >= 0 else { return body(-1) }
        // open() tidak memperbaiki izin file lama yang terlalu longgar.
        fchmod(fd, mode_t(0o600))
        let locked = flock(fd, exclusive ? LOCK_EX : LOCK_SH) == 0
        defer {
            if locked { flock(fd, LOCK_UN) }
            close(fd)
        }
        guard locked else { return body(-1) }
        return body(fd)
    }

    private static func write(_ token: String, to fd: Int32) {
        guard fd >= 0 else {
            writeAtomically(token)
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

    /// Fallback: file sementara 0600 sejak open (aman dari umask), lalu rename.
    private static func writeAtomically(_ token: String) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tempURL = dir.appendingPathComponent("http-token.\(UUID().uuidString).tmp")
        let fd = tempURL.path.withCString {
            open($0, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
        }
        guard fd >= 0 else { return }
        defer { close(fd) }
        fchmod(fd, mode_t(0o600))
        let bytes = Array(token.utf8)
        bytes.withUnsafeBytes { raw in
            var sent = 0
            while sent < bytes.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: sent), bytes.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
        fsync(fd)

        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            if (try? fm.replaceItemAt(url, withItemAt: tempURL,
                                       backupItemName: nil, options: [])) == nil {
                try? fm.removeItem(at: url)
                try? fm.moveItem(at: tempURL, to: url)
            }
        } else {
            try? fm.moveItem(at: tempURL, to: url)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try? fm.removeItem(at: tempURL)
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

/// Buang sisa payload yang sudah diumumkan tapi akan ditolak. Tanpa ini,
/// byte berikutnya terbaca sebagai header panjang dan stream jadi desinkron.
private func drainPayload(_ length: Int) {
    var remaining = min(max(length, 0), 64 * 1024 * 1024)
    let input = FileHandle.standardInput
    while remaining > 0 {
        let chunk = input.readData(ofLength: min(remaining, 64 * 1024))
        if chunk.isEmpty { break }
        remaining -= chunk.count
    }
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
    guard length > 0 && length < 10 * 1024 * 1024 else {
        drainPayload(Int(length))
        return .malformed
    }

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
    let data: Data
    do {
        data = try JSONSerialization.data(withJSONObject: dict)
    } catch {
        // Jangan pernah diam-diam membuang balasan: browser akan menggantung.
        FileHandle.standardError.write(Data("GettoNativeHost: gagal serialize respons: \(error)\n".utf8))
        let fallback = Data(#"{"ok":false,"message":"gagal serialize respons"}"#.utf8)
        var len = UInt32(fallback.count).littleEndian
        FileHandle.standardOutput.write(Data(bytes: &len, count: 4))
        FileHandle.standardOutput.write(fallback)
        return
    }
    var len = UInt32(data.count).littleEndian
    let header = Data(bytes: &len, count: 4)
    FileHandle.standardOutput.write(header)
    FileHandle.standardOutput.write(data)
}

/// Pembungkus nilai yang diakses dari closure `@Sendable`. Keselamatan di sini
/// dijamin `DispatchSemaphore` (penulis selesai sebelum penunggu bangun).
private final class SendableBox<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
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

    let sema = SendableBox(DispatchSemaphore(value: 0))
    let result = SendableBox<[String: Any]?>(nil)
    let task = URLSession.shared.dataTask(with: req) { data, response, error in
        defer { sema.value.signal() }
        guard error == nil,
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let data = data,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              obj["ok"] as? Bool == true else { return }
        result.value = obj
    }
    task.resume()
    // Timeout menghindari native host menggantung selamanya.
    if sema.value.wait(timeout: .now() + 4) == .timedOut { task.cancel() }
    return result.value
}

/// Fallback terakhir: URL scheme dengan HANYA parameter `url` (tanpa cookie,
/// referer, profil — tidak boleh bocor ke LaunchServices/log sistem).
private func openScheme(_ urlString: String) -> [String: Any] {
    guard var comps = URLComponents(string: "getto://add") else {
        return ["ok": false, "message": "URL scheme tidak valid"]
    }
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
            // LaunchServices sering tidak memanggil completion tepat waktu
            // meski proses sudah diluncurkan. Jangan laporkan gagal palsu.
            return ["ok": true, "message": "Dikirim ke Getto", "transport": "scheme"]
        }
        return ok
            ? ["ok": true, "message": "Dikirim ke Getto", "transport": "scheme"]
            : ["ok": false, "message": "Gagal membuka Getto"]
    }
    workspace.open(url)
    return ["ok": true, "message": "Dikirim ke Getto", "transport": "scheme"]
}

/// Defense-in-depth: terima http(s) dengan host atau magnet. Manifest browser
/// sudah membatasi pemanggil, tapi payload tetap divalidasi di sini.
private func isAllowedIncomingURL(_ raw: String) -> Bool {
    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return false }
    if t.lowercased().hasPrefix("magnet:?") { return true }
    guard let url = URL(string: t),
          let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = url.host, !host.isEmpty else { return false }
    return true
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
        guard ["ping", "hello", "add"].contains(action) else {
            writeMessage(["ok": false, "message": "Aksi tidak dikenal: \(action)"])
            continue
        }
        if action == "ping" {
            writeMessage(["ok": true, "message": "pong", "version": appVersion])
            continue
        }
        if action == "hello" {
            // Ekstensi mengambil token di sini, lalu bisa POST langsung ke
            // http://127.0.0.1:17842 dengan header X-Getto-Token. Token ini
            // identik dengan milik aplikasi (file + lock yang sama).
            writeMessage(["ok": true, "token": HostToken.readOrCreate(), "version": appVersion])
            continue
        }
        if action == "add" {
            let url = msg["url"] as? String ?? msg["pageUrl"] as? String ?? ""
            guard isAllowedIncomingURL(url) else {
                writeMessage(["ok": false, "message": "URL tidak valid"])
                continue
            }
            writeMessage(handleAdd(urlString: url,
                                   cookies: msg["cookies"] as? String,
                                   referer: msg["referer"] as? String,
                                   profile: msg["profile"] as? [String: Any]))
            continue
        }
    }
}
