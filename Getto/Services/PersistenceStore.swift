import Foundation

/// Kontrak penyimpanan agar QueueManager bisa diuji dengan store palsu.
protocol PersistenceStoring: AnyObject {
    func saveQueue(_ items: [DownloadItem])
    func loadQueue() -> [DownloadItem]
    func saveHistory(_ items: [DownloadItem])
    func loadHistory() -> [DownloadItem]
    func saveSettings(_ settings: AppSettings)
    func loadSettings() -> AppSettings
}

/// Penyimpanan state ke disk (JSON di Application Support) agar antrean
/// dan progres pulih setelah aplikasi ditutup/dibuka lagi.
/// File ditulis 0600; rahasia disimpan di Keychain, bukan di JSON.
final class PersistenceStore: PersistenceStoring {
    static let shared = PersistenceStore()

    private var baseURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Getto", isDirectory: true)
    }
    private var queueURL: URL { baseURL.appendingPathComponent("queue.json") }
    private var historyURL: URL { baseURL.appendingPathComponent("history.json") }
    private var settingsURL: URL { baseURL.appendingPathComponent("settings.json") }

    /// Kunci header yang tidak boleh ditulis ke JSON.
    private static let secretHeaderKeys: Set<String> = ["cookie", "authorization", "proxy-authorization"]
    /// Hindari menulis Keychain berulang kali tiap 2 detik saat progres video.
    private var lastItemSecrets: [UUID: [String: String]] = [:]

    private init() {
        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
    }

    // MARK: - Queue

    func saveQueue(_ items: [DownloadItem]) {
        do {
            // Pindahkan Cookie/Authorization per-item ke Keychain sebelum encode.
            var diskItems: [DownloadItem] = []
            diskItems.reserveCapacity(items.count)
            var nextSecrets: [UUID: [String: String]] = [:]
            for var item in items {
                let secrets = item.headers.filter { Self.secretHeaderKeys.contains($0.key.lowercased()) }
                if !secrets.isEmpty {
                    nextSecrets[item.id] = secrets
                    for key in secrets.keys { item.headers.removeValue(forKey: key) }
                    if lastItemSecrets[item.id] != secrets {
                        KeychainStore.setItemHeaders(secrets, for: item.id)
                    }
                } else if lastItemSecrets[item.id] != nil {
                    KeychainStore.deleteItemHeaders(for: item.id)
                }
                diskItems.append(item)
            }
            // Bersihkan entri Keychain untuk item yang sudah dihapus.
            for id in lastItemSecrets.keys where nextSecrets[id] == nil {
                KeychainStore.deleteItemHeaders(for: id)
            }
            lastItemSecrets = nextSecrets
            let data = try JSONEncoder().encode(diskItems)
            try writeSecure(data, to: queueURL)
        } catch {
            Logger.log("saveQueue gagal: \(error)")
        }
    }

    func loadQueue() -> [DownloadItem] {
        guard let data = try? Data(contentsOf: queueURL) else { return [] }
        // Jalur cepat: array valid.
        if let items = try? JSONDecoder().decode([DownloadItem].self, from: data) {
            return normalized(items)
        }
        // Penyelamatan per-item: satu entri korup shouldn't membuang seluruh antrean.
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let raw = object as? [[String: Any]] else {
            backupCorrupt(data, name: "queue")
            return []
        }
        let decoder = JSONDecoder()
        let items = raw.compactMap { dict -> DownloadItem? in
            guard let itemData = try? JSONSerialization.data(withJSONObject: dict),
                  let item = try? decoder.decode(DownloadItem.self, from: itemData) else { return nil }
            return item
        }
        backupCorrupt(data, name: "queue")
        return normalized(items)
    }

    // MARK: - History (arsip unduhan selesai, terpisah dari antrean aktif)

    func saveHistory(_ items: [DownloadItem]) {
        do {
            // Arsip riwayat tidak boleh membawa Cookie/Authorization per-item.
            // Item di antrean aktif sudah dibersihkan di saveQueue, tetapi salinan
            // yang diarsipkan dibuat dari item yang masih membawa header asli.
            let safe = items.map { QueueManager.sanitizeHistoryItem($0) }
            let data = try JSONEncoder().encode(safe)
            try writeSecure(data, to: historyURL)
        } catch {
            Logger.log("saveHistory gagal: \(error)")
        }
    }

    func loadHistory() -> [DownloadItem] {
        guard let data = try? Data(contentsOf: historyURL),
              let items = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return [] }
        return normalized(items)
    }

    private func normalized(_ items: [DownloadItem]) -> [DownloadItem] {
        items.map { item in
            var it = item
            if it.status == .downloading { it.status = .queued }
            let secrets = KeychainStore.itemHeaders(for: it.id)
            if !secrets.isEmpty {
                it.headers.merge(secrets) { _, new in new }
                lastItemSecrets[it.id] = secrets
            }
            return it
        }
    }

    private func backupCorrupt(_ data: Data, name: String) {
        let url = baseURL.appendingPathComponent("\(name).corrupt-\(Int(Date().timeIntervalSince1970)).json")
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        Logger.log("\(name).json korup — cadangan dibuat di \(url.lastPathComponent)")
    }

    // MARK: - Settings

    func saveSettings(_ settings: AppSettings) {
        var disk = settings
        // Rahasia dipindah ke Keychain sebelum encode.
        KeychainStore.set(settings.cookies, for: "settings.cookies")
        KeychainStore.set(settings.httpPassword, for: "settings.httpPassword")
        KeychainStore.setDictionary(settings.customHeaders.filter {
            Self.secretHeaderKeys.contains($0.key.lowercased())
        }, for: "settings.secretHeaders")
        disk.cookies = ""
        disk.httpPassword = ""
        disk.customHeaders = settings.customHeaders.filter {
            !Self.secretHeaderKeys.contains($0.key.lowercased())
        }
        do {
            let data = try JSONEncoder().encode(disk)
            try writeSecure(data, to: settingsURL)
        } catch {
            Logger.log("saveSettings gagal: \(error)")
        }
    }

    func loadSettings() -> AppSettings {
        var s: AppSettings
        if let data = try? Data(contentsOf: settingsURL),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            s = decoded
        } else {
            s = .default
        }
        // Migrasi dari file lama yang masih menyimpan rahasia plaintext.
        s.cookies = KeychainStore.string(for: "settings.cookies") ?? s.cookies
        s.httpPassword = KeychainStore.string(for: "settings.httpPassword") ?? s.httpPassword
        for (key, value) in KeychainStore.dictionary(for: "settings.secretHeaders") {
            s.customHeaders[key] = value
        }
        return s
    }

    // MARK: - Helpers

    private func writeSecure(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
