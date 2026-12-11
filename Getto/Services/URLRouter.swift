import AppKit
import Foundation

/// Satu titik masuk untuk semua URL yang dibuka Getto.
///
/// Dipakai oleh SwiftUI `.onOpenURL`, AppleEvent `kAEGetURL` di AppDelegate,
/// dan drag-and-drop di GettoApp. Semua parsing ada di sini supaya tidak ada
/// jalur ganda yang bisa menambah unduhan dua kali (SwiftUI dan AppleEvent
/// bisa menerima URL yang sama dalam satu kedipan).
enum URLRouter {
    /// Validasi terpusat untuk URL yang datang dari luar aplikasi (scheme,
    /// ekstensi, drag-and-drop). http/https/ftp dengan host yang sah diterima;
    /// `data:`, `blob:`, `file:`, dan `javascript:` ditolak. FTP didukung aria2
    /// dan diterima `ClipboardService`, jadi tidak boleh ditolak di sini.
    /// Magnet ditangani terpisah di `handle`.
    nonisolated static func isAllowedIncomingURL(_ raw: String) -> Bool {
        guard let comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(),
              supportedDownloadSchemes.contains(scheme),
              let host = comps.host, !host.isEmpty,
              comps.url != nil,
              !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return false }
        return true
    }

    /// State debounce dibungkus objek Sendable: variabel statis mutable
    /// tidak concurrency-safe, sedangkan akses di sini sudah dilindungi lock.
    private final class ClaimState: @unchecked Sendable {
        let lock = NSLock()
        var lastKey = ""
        var lastTime: TimeInterval = 0
    }
    private static let claimState = ClaimState()

    /// URL dari sistem (getto:, magnet:, atau file .torrent).
    static func handle(_ url: URL) {
        let key = url.absoluteString
        guard claim(key) else { return }
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "getto" {
                handleGetto(url)
            } else if scheme == "magnet" {
                guard QueueManager.shared.settings.handleMagnetLinksEnabled else {
                    Logger.log("magnet diabaikan (nonaktif di pengaturan)")
                    return
                }
                QueueManager.shared.addLinks(url.absoluteString)
            } else if url.pathExtension.lowercased() == "torrent" {
                guard QueueManager.shared.settings.handleTorrentFilesEnabled else {
                    Logger.log("file .torrent diabaikan (nonaktif di pengaturan)")
                    return
                }
                QueueManager.shared.addTorrentFile(url)
            } else if ["metalink", "meta4"].contains(url.pathExtension.lowercased()) {
                QueueManager.shared.addMetalinkFile(url)
            } else if url.isFileURL {
                // File lain yang di-drop: perlakukan sebagai teks URL/path.
                QueueManager.shared.addLinks(url.absoluteString)
            }
        }
    }

    /// Teks dari drag-and-drop. Bisa satu URL, URL scheme, atau banyak baris.
    static func handle(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !trimmed.contains("\n"),
           let url = URL(string: trimmed), url.scheme != nil {
            handle(url)
            return
        }
        guard claim("text:\(trimmed)") else { return }
        // Teks multi-baris bisa berisi magnet:; hormati pengaturan yang sama.
        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return }
        Task { @MainActor in
            var filtered = lines
            if !QueueManager.shared.settings.handleMagnetLinksEnabled {
                let before = filtered.count
                filtered.removeAll { $0.lowercased().hasPrefix("magnet:") }
                if filtered.count != before { Logger.log("magnet diabaikan (nonaktif di pengaturan)") }
            }
            guard !filtered.isEmpty else { return }
            NSApp.activate(ignoringOtherApps: true)
            QueueManager.shared.addLinks(filtered.joined(separator: "\n"))
        }
    }

    @MainActor
    private static func handleGetto(_ url: URL) {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            openAddSheet()
            return
        }
        let items = comps.queryItems ?? []
        guard let link = items.first(where: { $0.name == "url" })?.value,
              !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // getto://add tanpa parameter → sheet tambah (clipboard autofill).
            openAddSheet()
            return
        }
        // Header sudah dibangun oleh helper QueueManager. Allowlist terpusat
        // ada di QueueManager.addLinks — jangan difilter ulang di sini.
        var headers = QueueManager.headersFromScheme(comps)
        // Parameter `profile` (base64 JSON) adalah alternatif `h` untuk
        // klien lama;decode saja nilainya, tetap tanpa allowlist kedua.
        if headers.isEmpty,
           let encoded = items.first(where: { $0.name == "profile" })?.value,
           let data = Data(base64Encoded: encoded),
           let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] {
            headers = dict.filter { !$0.key.isEmpty && !$0.value.isEmpty }
        }
        guard isAllowedIncomingURL(link) else {
            Logger.log("URL scheme ditolak: skema/host tidak sah")
            return
        }
        QueueManager.shared.addLinks(link, headers: headers)
    }

    private static func openAddSheet() {
        NotificationCenter.default.post(name: .gettoOpenAddSheet, object: nil)
    }

    /// Debounce sangat singkat: onOpenURL dan AppleEvent sering membawa URL
    /// yang sama, tetapi pengguna bisa menambah URL yang sama beberapa kali
    /// secara sengaja dalam waktu < 1 detik. Jangan membuangnya.
    private static func claim(_ key: String) -> Bool {
        let state = claimState
        state.lock.lock()
        defer { state.lock.unlock() }
        let now = Date().timeIntervalSinceReferenceDate
        if key == state.lastKey, now - state.lastTime < 0.25 { return false }
        state.lastKey = key
        state.lastTime = now
        return true
    }
}
