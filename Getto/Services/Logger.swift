import AppKit
import Foundation
import os

/// Log debug terpusat; bisa dibuka lewat menu Bantuan → Tampilkan Log.
///
/// Semua pesan disaring oleh `redact` sebelum masuk os_log maupun file:
/// query URL dan nilai kunci sensitif tidak pernah ditulis. File log dirotasi
/// (maks 512 KB, satu backup .log.1) setiap kali ditulis.
enum Logger {
    private static let log = OSLog(subsystem: "com.getto.app", category: "getto")
    /// Buffer dibungkus objek Sendable; semua akses di bawah `lock`.
    private final class BufferState: @unchecked Sendable {
        let lock = NSLock()
        var lines: [String] = []
        /// Dibuat sekali, bukan per pesan: `log` dipanggil sangat sering
        /// (setiap baris aria2/yt-dlp dan tiap poll).
        let stampFormatter = ISO8601DateFormatter()
    }
    private static let bufferState = BufferState()
    private static let maxLines = 1000
    private static let maxLogBytes = 512 * 1024

    private static let urlRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(?:getto|https?)://[^\\s\"'<>\\]\\)]+",
        options: [.caseInsensitive]
    )
    /// Nilai kunci sensitif dibuang sampai akhir baris. Pola lama berhenti di
    /// `;`/`&` sehingga `Cookie: a=1; b=2` membocorkan `b=2`. Karena tiap
    /// kecocokan mencakup sisa baris, beberapa rahasia di baris berbeda tetap
    /// semuanya tersaring (dan rahasia di baris yang sama ikut terhapus).
    private static let secretRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(?i)\\b(cookie|set-cookie|authorization|x-getto-token|token|referer|password|secret|api[-_]?key|signature|h|profile)\\s*[:=][^\\r\\n]+",
        options: []
    )

    static func log(_ message: String) {
        let safe = redact(message)
        // %{public}@ sebelumnya membocorkan isi ke log sistem; pakai private.
        os_log("%{private}@", log: log, safe)
        bufferState.lock.lock()
        let stamp = bufferState.stampFormatter.string(from: Date())
        bufferState.lines.append("[\(stamp)] \(safe)")
        if bufferState.lines.count > maxLines {
            bufferState.lines.removeFirst(bufferState.lines.count - maxLines)
        }
        bufferState.lock.unlock()
    }

    /// Buang query/fragment dari URL dan nilai kunci sensitif dari teks.
    /// Dipakai otomatis oleh `log`, dan bisa dipanggil eksplisit caller.
    static func redact(_ text: String) -> String {
        var out = text
        // Regex mahal; pola URL hanya mungkin cocok bila ada "://".
        if out.contains("://"), let re = urlRegex {
            let matches = re.matches(in: out, options: [],
                                     range: NSRange(location: 0, length: (out as NSString).length))
            // Mundur agar NSRange lama tetap valid setelah tiap penggantian.
            for match in matches.reversed() {
                guard let range = Range(match.range, in: out) else { continue }
                out.replaceSubrange(range, with: sanitizedURL(String(out[range])))
            }
        }
        if let re = secretRegex {
            let matches = re.matches(in: out, options: [],
                                     range: NSRange(location: 0, length: (out as NSString).length))
            for match in matches.reversed() {
                guard let range = Range(match.range, in: out) else { continue }
                let keyRange = Range(match.range(at: 1), in: out).map { String(out[$0]) }
                out.replaceSubrange(range, with: "\(keyRange ?? "secret")=<redacted>")
            }
        }
        return out
    }

    /// Buang query/fragment DAN userinfo (`https://user:pass@host/...`).
    private static func sanitizedURL(_ raw: String) -> String {
        var base = raw
        var suffix = ""
        if let q = raw.firstIndex(of: "?") {
            base = String(raw[..<q])
            suffix = "?<redacted>"
        } else if let f = raw.firstIndex(of: "#") {
            base = String(raw[..<f])
        }
        guard let scheme = base.range(of: "://") else { return base + suffix }
        let authorityStart = scheme.upperBound
        let authorityEnd = base[authorityStart...].firstIndex(where: {
            $0 == "/" || $0 == "?" || $0 == "#"
        }) ?? base.endIndex
        let authority = String(base[authorityStart..<authorityEnd])
        if let at = authority.lastIndex(of: "@") {
            let host = String(authority[authority.index(after: at)...])
            base = String(base[..<authorityStart]) + "<redacted>@" + host
                + String(base[authorityEnd...])
        }
        return base + suffix
    }

    static func recentLines() -> String {
        bufferState.lock.lock(); defer { bufferState.lock.unlock() }
        return bufferState.lines.joined(separator: "\n")
    }

    static var logFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Getto/getto.log")
    }

    /// Tulis buffer ke disk dengan rotasi sederhana: satu backup, ukuran dibatasi.
    static func flushToFile() {
        bufferState.lock.lock()
        var lines = bufferState.lines
        bufferState.lock.unlock()

        // Potong dari depan sampai ukuran muat, lalu gabung SEKALI. Versi lama
        // menggabung ulang seluruh buffer tiap baris yang dibuang (O(n²)).
        var bytes = lines.reduce(0) { $0 + $1.utf8.count + 1 }
        var drop = 0
        while bytes > maxLogBytes, drop < lines.count {
            bytes -= lines[drop].utf8.count + 1
            drop += 1
        }
        if drop > 0 { lines.removeFirst(drop) }
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"

        let fm = FileManager.default
        let dir = logFileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if let size = (try? fm.attributesOfItem(atPath: logFileURL.path))?[.size] as? NSNumber,
           size.intValue > maxLogBytes {
            let backup = URL(fileURLWithPath: logFileURL.path + ".1")
            try? fm.removeItem(at: backup)
            try? fm.moveItem(at: logFileURL, to: backup)
        }
        try? text.write(to: logFileURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logFileURL.path)
        let backup = URL(fileURLWithPath: logFileURL.path + ".1")
        if fm.fileExists(atPath: backup.path) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
    }

    static func revealLog() {
        flushToFile()
        NSWorkspace.shared.open(logFileURL)
    }
}
