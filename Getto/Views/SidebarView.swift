import SwiftUI

// MARK: - Sidebar custom transparan: pill biru, badge, kategori.
// Transparan agar gradien jendela tembus (kaca biru seperti referensi),
// bukan panel abu native.

struct SidebarView: View {
    @Binding var selection: SidebarSelection
    @ObservedObject var queue: QueueManager
    /// Di jendela sempit sidebar menyusut menjadi rail ikon agar kolom daftar
    /// dan panel kanan tetap mendapat ruang.
    var compact: Bool = false
    @Environment(\.colorScheme) private var scheme

    private let library: [(SidebarSelection, String, String)] = [
        (.all, "arrow.down.circle", NSLocalizedString("sidebar.all", value: "Semua Unduhan", comment: "")),
        (.history, "clock.arrow.circlepath", NSLocalizedString("sidebar.history", value: "Riwayat", comment: "")),
        (.active, "clock", NSLocalizedString("sidebar.active", value: "Sedang Berjalan", comment: "")),
        (.queued, "tray.and.arrow.down", NSLocalizedString("sidebar.queued", value: "Dalam Antrean", comment: "")),
        (.completed, "checkmark.circle", NSLocalizedString("sidebar.done", value: "Selesai", comment: "")),
        (.torrents, "arrow.2.circlepath", NSLocalizedString("sidebar.torrent", value: "Torrent", comment: "")),
        (.media, "play.rectangle", NSLocalizedString("sidebar.media", value: "Video & Audio", comment: "")),
        (.failed, "xmark.circle", NSLocalizedString("sidebar.failed", value: "Gagal", comment: "")),
    ]

    private let categories: [(SidebarSelection, String, String)] = [
        (.documents, "folder", NSLocalizedString("cat.documents", value: "Dokumen", comment: "")),
        (.archives, "archivebox", NSLocalizedString("cat.archives", value: "Arsip", comment: "")),
        (.images, "photo", NSLocalizedString("cat.images", value: "Gambar", comment: "")),
        (.music, "music.note", NSLocalizedString("cat.music", value: "Musik", comment: "")),
        (.videos, "film", NSLocalizedString("cat.videos", value: "Video", comment: "")),
        (.apps, "app.badge", NSLocalizedString("cat.apps", value: "Aplikasi", comment: "")),
    ]

    var body: some View {
        ZStack {
            AppBackground()
            // Veil tipis agar sidebar terbaca sebagai panel kaca menyatu.
            Color.white.opacity(scheme == .dark ? 0.045 : 0.18).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Ruang untuk traffic lights (hiddenTitleBar).
                    Spacer().frame(height: 24)

                    // Header app
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.blue.gradient)
                                .frame(width: 34, height: 34)
                                .shadow(color: Color.blue.opacity(0.38), radius: 7, y: 3)
                            Image(systemName: "arrow.down.to.line")
                                .font(gettoFont(16, weight: .bold))
                                .foregroundColor(.white)
                        }
                        if !compact {
                            Text("Getto")
                                .font(gettoFont(15, weight: .bold, design: .rounded))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                    .padding(.horizontal, compact ? 0 : 12)
                    .padding(.bottom, compact ? 14 : 12)
                    .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Getto")

                    VStack(spacing: compact ? 4 : 2) {
                        ForEach(library, id: \.0) { item in
                            SidebarRow(sel: item.0, icon: item.1, title: item.2,
                                       count: counts[item.0] ?? 0, selected: selection == item.0,
                                       compact: compact) {
                                selection = item.0
                            }
                        }
                    }

                    if compact {
                        Rectangle()
                            .fill(Color.primary.opacity(0.10))
                            .frame(height: 1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 10)
                    } else {
                        HStack {
                            Text(NSLocalizedString("sidebar.section.categories", value: "Kategori", comment: ""))
                                .font(gettoFont(11, weight: .semibold))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 18)
                        .padding(.trailing, 8)
                        .padding(.top, 16)
                        .padding(.bottom, 4)
                        .accessibilityHidden(true)
                    }

                    VStack(spacing: compact ? 4 : 2) {
                        ForEach(categories, id: \.0) { item in
                            SidebarRow(sel: item.0, icon: item.1, title: item.2,
                                       count: counts[item.0] ?? 0, selected: selection == item.0,
                                       compact: compact) {
                                selection = item.0
                            }
                        }
                    }

                    Spacer(minLength: 20)
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
        }
    }

    /// Semua badge dihitung dalam SATU lintasan. Versi lama memfilter seluruh
    /// daftar sampai 8 kali per render (satu kali per baris sidebar).
    private var counts: [SidebarSelection: Int] {
        var c: [SidebarSelection: Int] = [:]
        c[.all] = queue.items.count
        c[.history] = queue.history.count
        for item in queue.items {
            switch item.status {
            case .downloading: c[.active, default: 0] += 1
            case .queued, .paused: c[.queued, default: 0] += 1
            case .completed: c[.completed, default: 0] += 1
            case .failed: c[.failed, default: 0] += 1
            case .seeding: break
            }
            if item.isTorrent { c[.torrents, default: 0] += 1 }
            if item.isMedia { c[.media, default: 0] += 1 }
            let category = item.fileCategory
            if category != .all { c[category, default: 0] += 1 }
        }
        return c
    }
}

private struct SidebarRow: View {
    let sel: SidebarSelection
    let icon: String
    let title: String
    let count: Int
    let selected: Bool
    var compact: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if compact {
                    compactLabel
                } else {
                    fullLabel
                }
            }
            .padding(.vertical, compact ? 7 : 6)
            .padding(.horizontal, compact ? 4 : 9)
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .background(
                RoundedRectangle(cornerRadius: compact ? 10 : 9, style: .continuous)
                    .fill(selected ? Color.blue : (hovering ? Color.primary.opacity(0.07) : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 10 : 9, style: .continuous)
                    .strokeBorder(selected ? Color.white.opacity(0.16) : Color.clear, lineWidth: 1)
            )
            .overlay(alignment: .topTrailing) {
                if compact && count > 0 {
                    Text(count > 99 ? "99+" : "\(count)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(selected ? .white : .secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(
                            Capsule().fill(selected ? Color.white.opacity(0.26) : Color.primary.opacity(0.10))
                        )
                        .offset(x: 0, y: -3)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(count > 0 ? "\(title), \(count)" : title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: NSLocalizedString("a11y.selectCategory", value: "Pilih kategori", comment: "")) {
            action()
        }
    }

    private var compactLabel: some View {
        Image(systemName: icon)
            .font(gettoFont(14, weight: .medium))
            .foregroundColor(selected ? .white.opacity(0.95) : .secondary)
            .frame(width: 24, height: 20)
    }

    private var fullLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(gettoFont(13.5, weight: .medium))
                .frame(width: 19)
                .foregroundColor(selected ? .white.opacity(0.95) : .secondary)
            Text(title)
                .font(gettoFont(12.5, weight: selected ? .semibold : .regular))
                .foregroundColor(selected ? .white : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .allowsTightening(true)
                .layoutPriority(1)
            Spacer(minLength: 4)
            if count > 0 {
                Text("\(count)")
                    .font(gettoFont(10.5, weight: .semibold))
                    .foregroundColor(selected ? .white.opacity(0.92) : .secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .fixedSize()
                    .background(
                        Capsule().fill(selected ? Color.white.opacity(0.26) : Color.primary.opacity(0.08))
                    )
            }
        }
    }
}
