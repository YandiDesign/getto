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
    private static var buffer: [String] = []
    private static let lock = NSLock()
    private static let maxLines = 1000
    private static let maxLogBytes = 512 * 1024

    private static let urlRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(?:getto|https?)://[^\\s\"'<>\\]\\)]+",
        options: [.caseInsensitive]
    )
    private static let secretRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(?i)\\b(cookie|set-cookie|authorization|x-getto-token|token|referer|password|secret|api[-_]?key|signature|h|profile)\\s*[:=]\\s*[^\\s,;&]+",
        options: []
    )

    static func log(_ message: String) {
        let safe = redact(message)
        // %{public}@ sebelumnya membocorkan isi ke log sistem; pakai private.
        os_log("%{private}@", log: log, safe)
        lock.lock()
        let stamp = ISO8601DateFormatter().string(from: Date())
        buffer.append("[\(stamp)] \(safe)")
        if buffer.count > maxLines { buffer.removeFirst(buffer.count - maxLines) }
        lock.unlock()
    }

    /// Buang query/fragment dari URL dan nilai kunci sensitif dari teks.
    /// Dipakai otomatis oleh `log`, dan bisa dipanggil eksplisit caller.
    static func redact(_ text: String) -> String {
        var out: NSString = text as NSString
        if let re = urlRegex {
            let matches = re.matches(in: out as String, options: [],
                                     range: NSRange(location: 0, length: out.length))
            // Mundur agar NSRange lama tetap valid setelah tiap penggantian.
            for match in matches.reversed() {
                let raw = out.substring(with: match.range)
                var safe = raw
                if let q = raw.firstIndex(of: "?") {
                    safe = String(raw[..<q]) + "?<redacted>"
                } else if let f = raw.firstIndex(of: "#") {
                    safe = String(raw[..<f])
                }
                out = out.replacingCharacters(in: match.range, with: safe) as NSString
            }
        }
        var result = out as String
        if let re = secretRegex {
            result = re.stringByReplacingMatches(
                in: result,
                options: [],
                range: NSRange(location: 0, length: (result as NSString).length),
                withTemplate: "$1=<redacted>"
            )
        }
        return result
    }

    static func recentLines() -> String {
        lock.lock(); defer { lock.unlock() }
        return buffer.joined(separator: "\n")
    }

    static var logFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Getto/getto.log")
    }

    /// Tulis buffer ke disk dengan rotasi sederhana: satu backup, ukuran dibatasi.
    static func flushToFile() {
        lock.lock()
        var lines = buffer
        lock.unlock()

        var text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        while text.utf8.count > maxLogBytes, !lines.isEmpty {
            lines.removeFirst()
            text = lines.joined(separator: "\n") + "\n"
        }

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
