import Foundation

/// Memasang manifest Native Messaging ke Chrome/Chromium/Brave/Edge
/// saat pertama dijalankan atau lewat tombol "Pasang integrasi".
enum NativeHostInstaller {
    static let hostName = "com.getto.host"

    static var browserPaths: [(name: String, dir: String)] {
        let home = NSHomeDirectory()
        return [
            ("Chrome", "\(home)/Library/Application Support/Google/Chrome/NativeMessagingHosts"),
            ("Chromium", "\(home)/Library/Application Support/Chromium/NativeMessagingHosts"),
            ("Brave", "\(home)/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts"),
            ("Edge", "\(home)/Library/Application Support/Microsoft Edge/NativeMessagingHosts"),
            ("Arc", "\(home)/Library/Application Support/Arc/User Data/NativeMessagingHosts")
        ]
    }

    static let idDefaultsKey = "getto.extensionID"
    // ID stabil ekstensi (dari `key` di manifest — terverifikasi cocok).
    static let placeholderID = "anjndmaheigemhmlojnfbjnllcddokdl"

    /// Firefox memakai folder dan format manifest berbeda (allowed_extensions).
    static let firefoxDirectory = NSHomeDirectory()
        + "/Library/Application Support/Mozilla/NativeMessagingHosts"
    static let firefoxManifestURL = URL(fileURLWithPath: firefoxDirectory)
        .appendingPathComponent("\(hostName).json")
    static let firefoxExtensionID = "getto@getto.app"

    /// ID terakhir yang dipasang via tombol (tersimpan antar launch).
    static var savedExtensionID: String {
        let saved = UserDefaults.standard.string(forKey: idDefaultsKey) ?? ""
        return QueueManager.isValidExtensionID(saved) ? saved : placeholderID
    }

    /// Tulis manifest ke semua browser. Kembalikan daftar yang berhasil.
    /// ID ikut disimpan agar launch berikutnya bisa repair path tanpa
    /// menimpa ID (bug lama: selalu ditulis ulang dengan ID contoh).
    @discardableResult
    static func install(extensionID: String) -> [String] {
        let id = extensionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard QueueManager.isValidExtensionID(id) else {
            Logger.log("ID ekstensi ditolak (harus 32 karakter a-p)")
            return []
        }
        UserDefaults.standard.set(id, forKey: idDefaultsKey)
        var installed = writeManifest(extensionID: id)
        if writeFirefoxManifest() { installed.append("Firefox") }
        return installed
    }

    /// Repair saat launch: tulis ulang manifest HANYA bila belum ada atau
    /// path binary-nya sudah tidak cocok (app pindah folder). ID tersimpan
    /// tidak pernah ditimpa di sini.
    static func repairIfNeeded() {
        guard let hostBinary = currentHostBinary() else { return }
        var needsWrite = false
        for (_, dir) in browserPaths {
            let url = URL(fileURLWithPath: (dir as NSString).appendingPathComponent("\(hostName).json"))
            guard manifestIsValid(at: url, hostBinary: hostBinary) else {
                needsWrite = true
                break
            }
        }
        // Firefox tidak boleh terlewat: manifest yang dihapus harus dibuat lagi
        // secara mandiri walaupun manifest Chromium masih valid.
        let needsFirefoxWrite = !manifestIsValid(at: firefoxManifestURL, hostBinary: hostBinary)
        if needsWrite {
            Logger.log("NativeHost repair Chromium (path/ID berubah)")
            writeManifest(extensionID: savedExtensionID)
        }
        if needsFirefoxWrite {
            Logger.log("NativeHost repair Firefox (manifest absen/path berubah)")
            _ = writeFirefoxManifest()
        }
    }

    /// Validasi manifest generik: nama, path biner, tipe, dan daftar ID.
    private static func manifestIsValid(at url: URL, hostBinary: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              json["name"] as? String == hostName,
              json["path"] as? String == hostBinary.path,
              json["type"] as? String == "stdio" else { return false }
        if url.path == firefoxManifestURL.path {
            return json["allowed_extensions"] as? [String] == [firefoxExtensionID]
        }
        return json["allowed_origins"] as? [String] == ["chrome-extension://\(savedExtensionID)/"]
    }

    private static func currentHostBinary() -> URL? {
        EngineProcessManager.shared.binaryPath(named: "GettoNativeHost")
            ?? Bundle.main.url(forAuxiliaryExecutable: "GettoNativeHost")
    }

    @discardableResult
    private static func writeManifest(extensionID: String) -> [String] {
        guard let hostBinary = currentHostBinary() else {
            Logger.log("NativeHost binary tidak ditemukan")
            return []
        }
        var ok: [String] = []
        for (name, dir) in browserPaths {
            do {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                let manifest: [String: Any] = [
                    "name": hostName,
                    "description": "Getto download manager native host",
                    "path": hostBinary.path,
                    "type": "stdio",
                    "allowed_origins": ["chrome-extension://\(extensionID)/"]
                ]
                let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("\(hostName).json")), options: .atomic)
                ok.append(name)
                Logger.log("NativeHost dipasang untuk \(name)")
            } catch {
                Logger.log("NativeHost gagal untuk \(name): \(error)")
            }
        }
        return ok
    }

    /// Firefox memakai `allowed_extensions` (bukan `allowed_origins`) dan folder
    /// profil berbeda. ID harus sama dengan `browser_specific_settings.gecko.id`
    /// di manifest.json ekstensi.
    @discardableResult
    private static func writeFirefoxManifest() -> Bool {
        guard let hostBinary = currentHostBinary() else { return false }
        let dir = firefoxDirectory
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let manifest: [String: Any] = [
                "name": hostName,
                "description": "Getto download manager native host",
                "path": hostBinary.path,
                "type": "stdio",
                "allowed_extensions": [firefoxExtensionID]
            ]
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("\(hostName).json")), options: .atomic)
            Logger.log("NativeHost dipasang untuk Firefox")
            return true
        } catch {
            Logger.log("NativeHost Firefox gagal: \(error)")
            return false
        }
    }

    static func isInstalled() -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: firefoxManifestURL.path) { return true }
        return browserPaths.contains { (_, dir) in
            fm.fileExists(atPath: (dir as NSString).appendingPathComponent("\(hostName).json"))
        }
    }
}
