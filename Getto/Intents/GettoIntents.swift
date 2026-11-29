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
        let created = QueueManager.shared.addLinks(text)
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
    }
}
