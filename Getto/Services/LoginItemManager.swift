import Foundation
import ServiceManagement

/// Jalankan Getto otomatis saat login memakai SMAppService (macOS 13+).
enum LoginItemManager {
    static var isEnabled: Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    static func setEnabled(_ enabled: Bool) {
        guard #available(macOS 13.0, *) else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            Logger.log("login-at-login = \(enabled)")
        } catch {
            Logger.log("login-at-login gagal: \(error)")
        }
    }
}
