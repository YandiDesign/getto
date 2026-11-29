import Foundation
import Combine

/// Jembatan Settings UI <-> AppSettings (Codable) di QueueManager.
@MainActor
final class SettingsViewModel: ObservableObject {
    /// Guard supaya penyalinan dari queue.settings tidak menulis balik dan
    /// memicu publisher QueueManager secara berulang (loop tak hingga).
    private var isSyncingFromQueue = false

    @Published var settings: AppSettings {
        didSet {
            guard !isSyncingFromQueue else { return }
            if oldValue.launchAtLogin != settings.launchAtLogin {
                LoginItemManager.setEnabled(settings.launchAtLogin)
            }
            // QueueManager kini terisolasi main actor; tulis lewat Task.
            let latest = settings
            Task { @MainActor in QueueManager.shared.settings = latest }
        }
    }
    @Published var nativeHostStatus: String = ""
    /// Hasil pasang per browser (nama browser yang berhasil ditulis).
    @Published var installResult: [String] = []
    @Published var installError: String?
    @Published var firefoxInstalled: Bool = false
    /// Versi yt-dlp — sengaja TIDAK dipakai untuk pesan error.
    @Published var ytDlpVersion: String = ""
    @Published var engineError: String?
    @Published var isUpdatingEngine = false

    init() {
        settings = QueueManager.shared.settings
        refreshNativeHostStatus()
    }

    /// Salin nilai queue.settings yang berubah dari luar (mis. DetailPanel
    /// menyalakan shutdownWhenDone) ke salinan UI. DidSet dilewati supaya
    /// tidak menulis balik ke QueueManager.
    func syncFromQueue(_ newValue: AppSettings) {
        isSyncingFromQueue = true
        settings = newValue
        isSyncingFromQueue = false
    }

    func refreshNativeHostStatus() {
        nativeHostStatus = NativeHostInstaller.isInstalled()
            ? NSLocalizedString("browser.installed", value: "Terpasang", comment: "")
            : NSLocalizedString("browser.notInstalled", value: "Belum dipasang", comment: "")
        let firefox = NSHomeDirectory()
            + "/Library/Application Support/Mozilla/NativeMessagingHosts/\(NativeHostInstaller.hostName).json"
        firefoxInstalled = FileManager.default.fileExists(atPath: firefox)
    }

    /// Pasang manifest. Mengembalikan daftar browser yang berhasil, supaya UI
    /// bisa menampilkan hasil per browser (bukan sekadar "Terpasang").
    @discardableResult
    func installNativeHost(extensionID: String) -> [String] {
        guard QueueManager.isValidExtensionID(extensionID) else {
            installResult = []
            installError = NSLocalizedString("err.badExtensionID",
                                             value: "ID ekstensi tidak valid (harus 32 karakter a–p).",
                                             comment: "")
            return []
        }
        let installed = NativeHostInstaller.install(extensionID: extensionID)
        installResult = installed
        installError = installed.isEmpty
            ? NSLocalizedString("err.installFailed", value: "Gagal menulis manifest ke browser mana pun.", comment: "")
            : nil
        refreshNativeHostStatus()
        Logger.log("NativeHost install: \(installed)")
        return installed
    }

    /// Terapkan bahasa (id/en/sistem) via AppleLanguages per-app.
    /// Berlaku penuh setelah aplikasi dimulai ulang.
    func applyLanguage(_ lang: String) {
        if lang == "system" {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([lang], forKey: "AppleLanguages")
        }
        UserDefaults.standard.synchronize()
        Logger.log("language -> \(lang)")
    }

    func updateYtDlp() {
        guard !isUpdatingEngine else { return }
        isUpdatingEngine = true
        engineError = nil
        Task {
            do {
                let out = try await MediaEngine.shared.updateEngine()
                await MainActor.run {
                    self.ytDlpVersion = out
                    self.isUpdatingEngine = false
                }
            } catch {
                await MainActor.run {
                    // Error tidak menimpa caption versi.
                    self.engineError = error.localizedDescription
                    self.isUpdatingEngine = false
                }
            }
        }
    }

    func checkYtDlpVersion() {
        Task {
            guard let ytDlp = EngineProcessManager.shared.binaryPath(named: "yt-dlp") else { return }
            let (out, _) = (try? await EngineProcessManager.shared.runOnce(executable: ytDlp, arguments: ["--version"])) ?? ("—", 0)
            await MainActor.run { self.ytDlpVersion = out.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }
}
