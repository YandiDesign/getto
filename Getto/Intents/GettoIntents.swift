import AppIntents
import AppKit
import Foundation

/// Ekspos aksi utama Getto ke Shortcuts, Spotlight, dan Apple Watch/Apple TV
/// lewat App Intents. Tetap kompatibel dengan macOS 13 / Xcode 14.3.
struct AddDownloadIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Download"
    static var description = IntentDescription("Add one or more links from text or the clipboard to Getto.")

    @Parameter(title: "Links", description: "One URL per line. Leave empty to read the clipboard.")
    var input: String?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = input?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? input!
            : (NSPasteboard.general.string(forType: .string) ?? "")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .result(dialog: IntentDialog("No links found in the clipboard."))
        }
        let created = await MainActor.run { QueueManager.shared.addLinks(text) }
        if created.isEmpty {
            return .result(dialog: IntentDialog("No valid download links found."))
        }
        await NSApp.activate(ignoringOtherApps: true)
        return .result(dialog: IntentDialog("Added \(created.count) download(s) to Getto."))
    }
}

struct PauseAllDownloadsIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause All Downloads"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await MainActor.run { QueueManager.shared.pauseAll() }
        return .result(dialog: IntentDialog("All downloads paused."))
    }
}

struct ResumeAllDownloadsIntent: AppIntent {
    static var title: LocalizedStringResource = "Resume All Downloads"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await MainActor.run { QueueManager.shared.resumeAll() }
        return .result(dialog: IntentDialog("All downloads resumed."))
    }
}

struct ToggleSlowModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Slow Mode"
    static var description = IntentDescription("Limit every download to 1 KB/s (fake pause).")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let enabled = await MainActor.run { () -> Bool in
            QueueManager.shared.toggleSlowMode()
            return QueueManager.shared.slowMode
        }
        return .result(dialog: IntentDialog(enabled ? "Slow mode on." : "Slow mode off."))
    }
}

struct GetDownloadStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Download Status"
    static var description = IntentDescription("Report how many downloads are active, queued, completed and failed.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let counts = await MainActor.run { () -> String in
            let q = QueueManager.shared
            let items = q.items
            return "\(items.filter { $0.status == .downloading }.count) active, \(items.filter { $0.status == .queued || $0.status == .paused }.count) queued, \(items.filter { $0.status == .completed }.count) completed, \(items.filter { $0.status == .failed }.count) failed. History: \(q.history.count)."
        }
        return .result(dialog: IntentDialog(stringLiteral: counts))
    }
}

struct CancelAllDownloadsIntent: AppIntent {
    static var title: LocalizedStringResource = "Cancel All Downloads"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let count = await MainActor.run { () -> Int in
            let q = QueueManager.shared
            let targets = q.items.filter { $0.status != .completed }
            q.cancel(targets, deleteFiles: false)
            return targets.count
        }
        return .result(dialog: IntentDialog("Cancelled \(count) download(s)."))
    }
}

struct SetSpeedLimitIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Speed Limit"
    @Parameter(title: "Speed limit in KB/s (0 = unlimited)")
    var kbps: Int

    func perform() async throws -> some IntentResult & ProvidesDialog {
        await MainActor.run {
            QueueManager.shared.settings.globalSpeedLimitKBps = max(0, kbps)
            QueueManager.shared.setSpeedLimit(QueueManager.shared.items, kbps: max(0, kbps))
        }
        return .result(dialog: IntentDialog("Speed limit set to \(max(0, kbps)) KB/s."))
    }
}

struct ScheduleDownloadsIntent: AppIntent {
    static var title: LocalizedStringResource = "Schedule Downloads"
    static var description = IntentDescription("Start all queued downloads after a number of minutes.")
    @Parameter(title: "Start after (minutes)")
    var minutes: Int

    func perform() async throws -> some IntentResult & ProvidesDialog {
        await MainActor.run {
            let q = QueueManager.shared
            q.schedule(q.items, at: Date().addingTimeInterval(Double(max(0, minutes)) * 60))
        }
        return .result(dialog: IntentDialog("Downloads scheduled in \(max(0, minutes)) minute(s)."))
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
            shortTitle: "Add Download",
            systemImageName: "arrow.down.circle"
        )
        AppShortcut(
            intent: PauseAllDownloadsIntent(),
            phrases: ["Pause all downloads in \(.applicationName)"],
            shortTitle: "Pause All Downloads",
            systemImageName: "pause.circle"
        )
        AppShortcut(
            intent: ResumeAllDownloadsIntent(),
            phrases: ["Resume all downloads in \(.applicationName)"],
            shortTitle: "Resume All Downloads",
            systemImageName: "play.circle"
        )
        AppShortcut(
            intent: ToggleSlowModeIntent(),
            phrases: ["Toggle slow mode in \(.applicationName)"],
            shortTitle: "Toggle Slow Mode",
            systemImageName: "tortoise"
        )
        AppShortcut(
            intent: GetDownloadStatusIntent(),
            phrases: ["Download status in \(.applicationName)"],
            shortTitle: "Download Status",
            systemImageName: "chart.bar"
        )
        AppShortcut(
            intent: CancelAllDownloadsIntent(),
            phrases: ["Cancel all downloads in \(.applicationName)"],
            shortTitle: "Cancel All Downloads",
            systemImageName: "xmark.circle"
        )
        AppShortcut(
            intent: SetSpeedLimitIntent(),
            phrases: ["Set download speed limit in \(.applicationName)"],
            shortTitle: "Set Speed Limit",
            systemImageName: "gauge"
        )
        AppShortcut(
            intent: ScheduleDownloadsIntent(),
            phrases: ["Schedule downloads in \(.applicationName)"],
            shortTitle: "Schedule Downloads",
            systemImageName: "calendar"
        )
    }
}
