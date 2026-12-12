import AppIntents
import AppKit
import Foundation

/// Ekspos aksi utama Getto ke Shortcuts, Spotlight, dan Apple Watch/Apple TV
/// lewat App Intents. Tetap kompatibel dengan macOS 13 / Xcode 14.3.
///
/// Semua judul/deskripsi memakai KUNCI Localizable.strings (bukan literal
/// Inggris) agar Shortcuts mengikuti bahasa in-app (id/en).
private func intentString(_ key: String, _ fallback: String) -> String {
    NSLocalizedString(key, value: fallback, comment: "")
}

struct AddDownloadIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.add.title"
    static var description = IntentDescription("intent.add.description")

    @Parameter(title: "intent.add.param.links", description: "intent.add.param.links.description")
    var input: String?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = input?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? input!
            : (NSPasteboard.general.string(forType: .string) ?? "")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .result(dialog: IntentDialog(stringLiteral:
                intentString("intent.add.dialog.noLinks", "No links found in the clipboard.")))
        }
        let created = await MainActor.run { QueueManager.shared.addLinks(text) }
        if created.isEmpty {
            return .result(dialog: IntentDialog(stringLiteral:
                intentString("intent.add.dialog.invalid", "No valid download links found.")))
        }
        await NSApp.activate(ignoringOtherApps: true)
        return .result(dialog: IntentDialog(stringLiteral: String(format:
            intentString("intent.add.dialog.added", "Added %d download(s) to Getto."), created.count)))
    }
}

struct PauseAllDownloadsIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.pauseAll.title"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await MainActor.run { QueueManager.shared.pauseAll() }
        return .result(dialog: IntentDialog(stringLiteral:
            intentString("intent.pauseAll.dialog", "All downloads paused.")))
    }
}

struct ResumeAllDownloadsIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.resumeAll.title"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await MainActor.run { QueueManager.shared.resumeAll() }
        return .result(dialog: IntentDialog(stringLiteral:
            intentString("intent.resumeAll.dialog", "All downloads resumed.")))
    }
}

struct ToggleSlowModeIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.slow.title"
    static var description = IntentDescription("intent.slow.description")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let enabled = await MainActor.run { () -> Bool in
            QueueManager.shared.toggleSlowMode()
            return QueueManager.shared.slowMode
        }
        return .result(dialog: IntentDialog(stringLiteral: enabled
            ? intentString("intent.slow.on", "Slow mode on.")
            : intentString("intent.slow.off", "Slow mode off.")))
    }
}

struct GetDownloadStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.status.title"
    static var description = IntentDescription("intent.status.description")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let counts = await MainActor.run { () -> String in
            let q = QueueManager.shared
            let items = q.items
            return String(format: intentString("intent.status.format",
                                               "%d active, %d queued, %d completed, %d failed. History: %d."),
                          items.filter { $0.status == .downloading }.count,
                          items.filter { $0.status == .queued || $0.status == .paused }.count,
                          items.filter { $0.status == .completed }.count,
                          items.filter { $0.status == .failed }.count,
                          q.history.count)
        }
        return .result(dialog: IntentDialog(stringLiteral: counts))
    }
}

struct CancelAllDownloadsIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.cancelAll.title"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let count = await MainActor.run { () -> Int in
            let q = QueueManager.shared
            let targets = q.items.filter { $0.status != .completed }
            q.cancel(targets, deleteFiles: false)
            return targets.count
        }
        return .result(dialog: IntentDialog(stringLiteral: String(format:
            intentString("intent.cancelAll.dialog", "Cancelled %d download(s)."), count)))
    }
}

struct SetSpeedLimitIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.speed.title"
    @Parameter(title: "intent.speed.param")
    var kbps: Int

    func perform() async throws -> some IntentResult & ProvidesDialog {
        await MainActor.run {
            // Hanya batas GLOBAL: menimpa batas per-item menghapus pengaturan
            // khusus yang sudah dibuat pengguna untuk unduhan tertentu.
            QueueManager.shared.settings.globalSpeedLimitKBps = max(0, kbps)
        }
        return .result(dialog: IntentDialog(stringLiteral: String(format:
            intentString("intent.speed.dialog", "Speed limit set to %d KB/s."), max(0, kbps))))
    }
}

struct ScheduleDownloadsIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.schedule.title"
    static var description = IntentDescription("intent.schedule.description")
    @Parameter(title: "intent.schedule.param")
    var minutes: Int

    func perform() async throws -> some IntentResult & ProvidesDialog {
        await MainActor.run {
            let q = QueueManager.shared
            // Jangan menjadwalkan ulang item yang sudah selesai.
            q.schedule(q.items.filter { $0.status != .completed },
                       at: Date().addingTimeInterval(Double(max(0, minutes)) * 60))
        }
        return .result(dialog: IntentDialog(stringLiteral: String(format:
            intentString("intent.schedule.dialog", "Downloads scheduled in %d minute(s)."), max(0, minutes))))
    }
}

struct GettoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddDownloadIntent(),
            phrases: [
                "Add download with \(.applicationName)",
                "Download this link with \(.applicationName)",
                "Add links to \(.applicationName)"
            ],
            shortTitle: "intent.short.add",
            systemImageName: "arrow.down.circle"
        )
        AppShortcut(
            intent: PauseAllDownloadsIntent(),
            phrases: ["Pause all downloads in \(.applicationName)"],
            shortTitle: "intent.short.pauseAll",
            systemImageName: "pause.circle"
        )
        AppShortcut(
            intent: ResumeAllDownloadsIntent(),
            phrases: ["Resume all downloads in \(.applicationName)"],
            shortTitle: "intent.short.resumeAll",
            systemImageName: "play.circle"
        )
        AppShortcut(
            intent: ToggleSlowModeIntent(),
            phrases: ["Toggle slow mode in \(.applicationName)"],
            shortTitle: "intent.short.slow",
            systemImageName: "tortoise"
        )
        AppShortcut(
            intent: GetDownloadStatusIntent(),
            phrases: ["Download status in \(.applicationName)"],
            shortTitle: "intent.short.status",
            systemImageName: "chart.bar"
        )
        AppShortcut(
            intent: CancelAllDownloadsIntent(),
            phrases: ["Cancel all downloads in \(.applicationName)"],
            shortTitle: "intent.short.cancelAll",
            systemImageName: "xmark.circle"
        )
        AppShortcut(
            intent: SetSpeedLimitIntent(),
            phrases: ["Set download speed limit in \(.applicationName)"],
            shortTitle: "intent.short.speed",
            systemImageName: "gauge"
        )
        AppShortcut(
            intent: ScheduleDownloadsIntent(),
            phrases: ["Schedule downloads in \(.applicationName)"],
            shortTitle: "intent.short.schedule",
            systemImageName: "calendar"
        )
    }
}
