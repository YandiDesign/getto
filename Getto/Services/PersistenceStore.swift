import Foundation
import Darwin

/// Kontrak penyimpanan agar QueueManager bisa diuji dengan store palsu.
protocol PersistenceStoring: AnyObject {
    func saveQueue(_ items: [DownloadItem])
    func loadQueue() -> [DownloadItem]
    func saveHistory(_ items: [DownloadItem])
    func loadHistory() -> [DownloadItem]
    func saveSettings(_ settings: AppSettings)
    func loadSettings() -> AppSettings
    /// Tunggu semua tulisan yang tertunda selesai (dipakai saat aplikasi keluar).
    func flush()
}

extension PersistenceStoring {
    func flush() {}
}

/// Penyimpanan state ke disk (JSON di Application Support) agar antrean
/// dan progres pulih setelah aplikasi ditutup/dibuka lagi.
/// File ditulis 0600; rahasia disimpan di Keychain, bukan di JSON.
final class PersistenceStore: PersistenceStoring, @unchecked Sendable {
    static let shared = PersistenceStore()

    /// Semua tulis/baca disk diserialkan di sini. JSON encode antrean besar dan
    /// panggilan Keychain tidak boleh berjalan di MainActor.
    private let ioQueue = DispatchQueue(label: "com.getto.persistence", qos: .utility)

    private var baseURL: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Getto", isDirectory: true)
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
        ioQueue.async { [weak self] in self?.saveQueueNow(items) }
    }

    /// Asinkron: nilai `items` (struct) sudah disalin, jadi aman dilepas ke
    /// antrean latar.
    private func saveQueueNow(_ items: [DownloadItem]) {
        do {
            // Pindahkan Cookie/Authorization per-item ke Keychain sebelum encode.
            var diskItems: [DownloadItem] = []
            diskItems.reserveCapacity(items.count)
            var nextSecrets: [UUID: [String: String]] = [:]
            for var item in items {
                let secrets = item.headers.filter { Self.secretHeaderKeys.contains($0.key.lowercased()) }
                item.hasStoredSecrets = !secrets.isEmpty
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
        ioQueue.sync { loadQueueNow() }
    }

    private func loadQueueNow() -> [DownloadItem] {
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
        // Backup hanya bila ada entri yang benar-benar hilang. Bila salvage
        // berhasil menyelamatkan semua item, file itu tidak korup secara substansi
        // — jangan membuat backup baru tiap kali aplikasi diluncurkan.
        if items.count < raw.count {
            backupCorrupt(data, name: "queue")
        }
        return normalized(items)
    }

    // MARK: - History (arsip unduhan selesai, terpisah dari antrean aktif)

    func saveHistory(_ items: [DownloadItem]) {
        ioQueue.async { [weak self] in self?.saveHistoryNow(items) }
    }

    private func saveHistoryNow(_ items: [DownloadItem]) {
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
        ioQueue.sync { loadHistoryNow() }
    }

    private func loadHistoryNow() -> [DownloadItem] {
        guard let data = try? Data(contentsOf: historyURL),
              let items = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return [] }
        // Riwayat sudah disanitasi saat diarsipkan — TIDAK perlu Keychain.
        // Mengambilnya satu per satu untuk ratusan entri membuat app macet
        // di main thread saat startup (SecItemCopyMatching sangat lambat).
        return items.map { item in
            var it = item
            if it.status == .downloading { it.status = .queued }
            return it
        }
    }

    private func normalized(_ items: [DownloadItem]) -> [DownloadItem] {
        items.map { item in
            var it = item
            if it.status == .downloading { it.status = .queued }
            // Hanya item yang ditandai punya rahasia di Keychain yang dibaca.
            // queue.json lama (tanpa penanda) tidak memicu SecItemCopyMatching
            // sama sekali — ini yang menyebabkan startup/test host macet.
            guard it.hasStoredSecrets else { return it }
            let secrets = KeychainStore.itemHeaders(for: it.id)
            if !secrets.isEmpty {
                it.headers.merge(secrets) { _, new in new }
                lastItemSecrets[it.id] = secrets
            }
            return it
        }
    }

    private func backupCorrupt(_ data: Data, name: String) {
        // Milidetik + UUID: dua korupsi dalam detik yang sama tidak boleh saling menimpa.
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let unique = UUID().uuidString.prefix(8)
        let url = baseURL.appendingPathComponent("\(name).corrupt-\(stamp)-\(unique).json")
        try? writeSecure(data, to: url)
        Logger.log("\(name).json korup — cadangan dibuat di \(url.lastPathComponent)")
    }

    // MARK: - Settings

    func saveSettings(_ settings: AppSettings) {
        ioQueue.async { [weak self] in self?.saveSettingsNow(settings) }
    }

    private func saveSettingsNow(_ settings: AppSettings) {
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
        ioQueue.sync { loadSettingsNow() }
    }

    private func loadSettingsNow() -> AppSettings {
        var s: AppSettings
        var needsScrub = false
        if let data = try? Data(contentsOf: settingsURL),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            s = decoded
            // File lama menyimpan rahasia plaintext: tandai untuk ditulis ulang
            // dalam bentuk bersih setelah nilai dipindah ke Keychain.
            needsScrub = !decoded.cookies.isEmpty || !decoded.httpPassword.isEmpty ||
                decoded.customHeaders.keys.contains {
                    Self.secretHeaderKeys.contains($0.lowercased())
                }
        } else {
            s = .default
        }
        // Migrasi dari file lama yang masih menyimpan rahasia plaintext.
        s.cookies = KeychainStore.string(for: "settings.cookies") ?? s.cookies
        s.httpPassword = KeychainStore.string(for: "settings.httpPassword") ?? s.httpPassword
        for (key, value) in KeychainStore.dictionary(for: "settings.secretHeaders") {
            s.customHeaders[key] = value
        }
        if needsScrub { saveSettings(s) }
        return s
    }

    /// Tunggu antrean I/O kosong. Dipanggil saat aplikasi keluar agar tulisan
    /// terakhir tidak hilang.
    func flush() {
        ioQueue.sync {}
    }

    // MARK: - Helpers

    /// Tulis ke file sementara berizin 0600 dulu, baru `rename()` atomik ke
    /// tujuan. `.atomic` + chmod setelahnya membuka jendela singkat di mana
    /// file berisi rahasia bisa terbaca dengan izin default (0644).
    private func writeSecure(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let temp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: temp) }
        // Buat file dengan 0600 SEBELUM ada byte ditulis, bukan `.atomic` +
        // chmod setelahnya (jendela singkat file 0644 berisi rahasia).
        guard fm.createFile(atPath: temp.path, contents: nil,
                            attributes: [.posixPermissions: 0o600]) else {
            throw POSIXError(.EIO)
        }
        let handle = try FileHandle(forWritingTo: temp)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        let replaced = temp.path.withCString { src in
            url.path.withCString { dst in rename(src, dst) }
        }
        if replaced != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
