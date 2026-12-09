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
    /// Daftar ini sengaja lebih luas dari sebelumnya: yt-dlp mendukung ribuan
    /// situs, dan link dari situs yang tidak terdaftar dulu jatuh ke unduhan
    /// HTTP biasa (aria2 menyimpan halaman HTML, bukan video).
    private static let videoHosts: Set<String> = [
        // Global
        "youtube.com", "youtu.be", "tiktok.com", "instagram.com",
        "twitter.com", "x.com", "facebook.com", "fb.watch", "vimeo.com",
        "twitch.tv", "soundcloud.com", "dailymotion.com", "reddit.com",
        "redd.it", "streamable.com", "rumble.com", "odysee.com",
        "bilibili.com", "nicovideo.jp", "bandcamp.com", "mixcloud.com",
        "archive.org", "bitchute.com", "lbry.tv", "ted.com",
        "pinterest.com", "tumblr.com", "linkedin.com", "snapchat.com",
        "likee.video", "kwai.com", "triller.co", "clapperapp.com",
        // Asia / regional
        "youku.com", "iqiyi.com", "weibo.com", "douyin.com",
        "hotstar.com", "zee5.com", "sonyliv.com", "viu.com",
        "nimo.tv", "afreecatv.com", "naver.com", "kakao.com"
    ]

    static func isVideoURL(_ s: String) -> Bool {
        guard let url = URL(string: s), let rawHost = url.host?.lowercased() else { return false }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        if videoHosts.contains(host) { return true }
        // Subdomain resmi (mis. m.youtube.com, music.youtube.com).
        return videoHosts.contains { host.hasSuffix("." + $0) }
    }

    /// Tebakan konservatif: URL tanpa ekstensi berkas yang jelas kemungkinan
    /// besar halaman media, bukan berkas langsung. Dipakai sheet Tambah untuk
    /// menawarkan mode video/audio pada situs yang belum terdaftar.
    static func looksLikeMediaPage(_ s: String) -> Bool {
        guard let url = URL(string: s), url.host != nil else { return false }
        let last = url.lastPathComponent.lowercased()
        guard !last.isEmpty else { return true }
        let ext = (last as NSString).pathExtension
        if ext.isEmpty { return true }
        let fileExts: Set<String> = [
            "zip", "rar", "7z", "tar", "gz", "bz2", "xz", "dmg", "pkg",
            "iso", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx",
            "txt", "csv", "epub", "png", "jpg", "jpeg", "gif", "webp",
            "svg", "heic", "tiff", "mp3", "m4a", "flac", "wav", "aac",
            "mp4", "mkv", "webm", "mov", "avi", "exe", "apk"
        ]
        return !fileExts.contains(ext)
    }
}
