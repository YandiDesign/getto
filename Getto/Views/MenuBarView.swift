import SwiftUI

/// Isi MenuBarExtra: ringkasan kecepatan + progres agregat + unduhan aktif.
struct MenuBarView: View {
    @ObservedObject var queue: QueueManager

    private var active: [DownloadItem] { queue.items.filter { $0.status == .downloading } }

    private var aggregateProgress: Double {
        let targets = queue.items.filter { $0.status == .downloading || $0.status == .queued }
        let total = targets.reduce(Int64(0)) { $0 + max($1.totalBytes, $1.downloadedBytes) }
        guard total > 0 else { return 0 }
        let done = targets.reduce(Int64(0)) { $0 + $1.downloadedBytes }
        return min(1, max(0, Double(done) / Double(total)))
    }

    var body: some View {
        let totalSpeed = active.reduce(0) { $0 + $1.speedBytesPerSec }
        HStack(spacing: 8) {
            // Dock badge hanya menghitung item; ring ini memberi informasi
            // progres agregat tanpa menyentuh QueueManager.
            ProgressView(value: aggregateProgress)
                .progressViewStyle(.circular)
                .frame(width: 20, height: 20)
            Text("\(formatSpeed(totalSpeed)) • \(active.count) \(NSLocalizedString("menubar.active", value: "aktif", comment: ""))")
                .font(.caption)
        }
        if !queue.speedHistory.isEmpty {
            SpeedSparkline(samples: queue.speedHistory, color: .accentColor)
                .frame(height: 22)
                .accessibilityHidden(true)
        }
        Divider()
        if active.isEmpty {
            Text(NSLocalizedString("menubar.noActive", value: "Tidak ada unduhan aktif", comment: ""))
                .font(.caption).foregroundColor(.secondary)
        } else {
            ForEach(active.prefix(5)) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.fileName).lineLimit(1).font(.caption)
                    ProgressView(value: item.progress).frame(width: 180)
                    HStack(spacing: 8) {
                        Button(NSLocalizedString("menu.pause", value: "Pause", comment: "")) {
                            queue.pause(item)
                        }
                        Button(NSLocalizedString("menubar.reveal", value: "Tampilkan di Finder", comment: "")) {
                            NSWorkspace.shared.selectFile(item.destinationPath,
                                inFileViewerRootedAtPath: (item.destinationPath as NSString).deletingLastPathComponent)
                        }
                    }
                    .font(.caption2)
                }
            }
            if active.count > 5 {
                Text(String(format: NSLocalizedString("menubar.others", value: "+%d lainnya", comment: ""), active.count - 5))
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
        Divider()
        Button(NSLocalizedString("menu.pauseAll", value: "Jeda Semua", comment: "")) { queue.pauseAll() }
        Button(NSLocalizedString("menu.resumeAll", value: "Lanjutkan Semua", comment: "")) { queue.resumeAll() }
        Divider()
        // Dibungkus Group: ViewBuilder hanya menerima 10 view langsung.
        Group {
            Button(NSLocalizedString("menubar.paste", value: "Tempel link…", comment: "")) {
                NSApp.activate(ignoringOtherApps: true)
                NotificationCenter.default.post(name: .gettoOpenAddSheet, object: nil)
            }
            Button(NSLocalizedString("menubar.folder", value: "Buka Folder Unduhan", comment: "")) {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: queue.settings.downloadDirectory)
            }
            Button(NSLocalizedString("menubar.open", value: "Buka Getto", comment: "")) {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}

extension Notification.Name {
    static let gettoOpenAddSheet = Notification.Name("getto.openAddSheet")
    /// Gear toolbar / menu → GettoApp membuka scene Settings.
    static let gettoOpenSettings = Notification.Name("getto.openSettings")
    /// CommandMenu Find → fokus kolom cari di DownloadListView.
    static let gettoFocusSearch = Notification.Name("getto.focusSearch")
}
