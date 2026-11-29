import AppKit
import Foundation

/// Baca isi clipboard; dipakai AddSheet untuk autofill URL.
enum ClipboardService {
    /// Semua URL http/https/ftp/magnet yang ditemukan di teks.
    /// Mendukung satu per baris **atau** dipisah spasi, sehingga paste
    /// campuran dari browser tetap terbaca.
    static func extractURLs(from text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let tokens = trimmed.components(separatedBy: .whitespacesAndNewlines)
            // URL sering dibungkus "(…)" atau "[…]" di teks/ Markdown;
            // buang juga tanda tutupnya agar validasi URL tidak gagal.
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>()[]")) }
            .filter { !$0.isEmpty }
        return tokens.filter { isDownloadableURL($0) }
    }

    /// Semua URL http/https/magnet yang ditemukan di clipboard.
    static func urlsInClipboard() -> [String] {
        guard let text = NSPasteboard.general.string(forType: .string) else { return [] }
        return extractURLs(from: text)
    }

    static func isDownloadableURL(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasPrefix("magnet:?") { return true }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https", "ftp"].contains(scheme)
    }

    /// Daftar host situs video. Perbandingan memakai host URL, bukan substring,
    /// agar `fox.com` tidak salah dikenali sebagai `x.com`.
    private static let videoHosts: Set<String> = [
        "youtube.com", "youtu.be", "tiktok.com", "instagram.com",
        "twitter.com", "x.com", "facebook.com", "fb.watch", "vimeo.com"
    ]

    static func isVideoURL(_ s: String) -> Bool {
        guard let url = URL(string: s), let rawHost = url.host?.lowercased() else { return false }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        if videoHosts.contains(host) { return true }
        // Subdomain resmi (mis. m.youtube.com, music.youtube.com).
        return videoHosts.contains { host.hasSuffix("." + $0) }
    }
}
