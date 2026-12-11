import SwiftUI
import AppKit

// MARK: - Font semantik (Dynamic Type)

/// Font Getto: mengikuti **Dynamic Type** sistem DAN skala UI pengguna.
///
/// Ukuran `size` dipakai untuk memilih gaya dasar; point size diambil dari
/// `NSFont.preferredFont(forTextStyle:)` lalu dikalikan `getto.uiScale`.
/// Point size dibulatkan ke bilangan bulat agar Core Text melakukan hinting
/// pixel-aligned — teks tetap tajam (TIDAK memakai `.scaleEffect`, yang
/// merasterisasi glyph dan membuat huruf buram).
/// Cache font. `NSFont.preferredFont` + UserDefaults dipanggil puluhan kali
/// per kartu pada tiap render; tanpa cache ini main thread sibuk dan drag
/// terasa tersendat. Kunci menyertakan skala UI agar perubahan skala berlaku.
/// Cache dibungkus objek Sendable; semua aksesnya di bawah `lock`.
private final class FontCache: @unchecked Sendable {
    let lock = NSLock()
    var values: [String: Font] = [:]
}
private let gettoFontCache = FontCache()

func gettoFont(_ size: CGFloat,
               weight: Font.Weight = .regular,
               design: Font.Design = .default) -> Font {
    let raw = UserDefaults.standard.object(forKey: "getto.uiScale") as? Double ?? 1.0
    let scale = min(2.0, max(0.75, raw))
    let key = "\(size)|\(weight)|\(design)|\(scale)"
    gettoFontCache.lock.lock()
    if let cached = gettoFontCache.values[key] {
        gettoFontCache.lock.unlock()
        return cached
    }
    gettoFontCache.lock.unlock()

    let style: NSFont.TextStyle
    switch size {
    case ..<11: style = .caption2
    case ..<12: style = .caption1
    case ..<13: style = .footnote
    case ..<14: style = .subheadline
    case ..<16: style = .body
    case ..<19: style = .headline
    case ..<23: style = .title3
    case ..<28: style = .title2
    case ..<36: style = .title1
    default: style = .largeTitle
    }
    let base = NSFont.preferredFont(forTextStyle: style).pointSize
    let pt = max(9, (base * scale).rounded(.toNearestOrAwayFromZero))
    let font = Font.system(size: pt, weight: weight, design: design)
    gettoFontCache.lock.lock()
    if gettoFontCache.values.count > 256 { gettoFontCache.values.removeAll() }
    gettoFontCache.values[key] = font
    gettoFontCache.lock.unlock()
    return font
}

// MARK: - Format angka (dipakai lintas view)

func formatBytes(_ n: Int64) -> String {
    guard n > 0 else { return "—" }
    let b = Double(n)
    if b >= 1_073_741_824 { return String(format: "%.1f GB", b / 1_073_741_824) }
    if b >= 1_048_576 { return String(format: "%.1f MB", b / 1_048_576) }
    if b >= 1024 { return String(format: "%.0f KB", b / 1024) }
    return "\(n) B"
}

func formatSpeed(_ n: Int64) -> String {
    guard n > 0 else { return "—" }
    return formatBytes(n) + "/s"
}

func formatETA(_ s: Int64) -> String {
    guard s > 0 else { return "—" }
    if s >= 3600 {
        return String(format: NSLocalizedString("eta.hours", value: "%d jam %d mnt", comment: ""),
                      s / 3600, (s % 3600) / 60)
    }
    if s >= 60 {
        return String(format: NSLocalizedString("eta.minutes", value: "%d mnt %d dtk", comment: ""),
                      s / 60, s % 60)
    }
    return String(format: NSLocalizedString("eta.seconds", value: "%d dtk", comment: ""), s)
}

func iconForFile(_ name: String) -> String {
    let ext = (name as NSString).pathExtension.lowercased()
    switch ext {
    case "pdf": return "doc.richtext"
    case "zip", "rar", "7z", "tar", "gz": return "archivebox"
    case "dmg", "pkg", "iso", "app": return "app.badge"
    case "png", "jpg", "jpeg", "gif", "webp", "heic": return "photo"
    case "mp3", "m4a", "opus", "flac", "wav", "aac": return "music.note"
    case "mp4", "mkv", "webm", "mov", "avi": return "film"
    case "torrent": return "magnet"
    default: return "doc"
    }
}

// MARK: - Latar jendela (gradien vertikal halus, terang/gelap adaptif)

/// Gradien vertikal tipis, bukan warna datar. Tiap kolom memakai gradien yang
/// sama dan tingginya sama, jadi tidak ada "sambungan" antar kolom.
struct AppBackground: View {
    @Environment(\.colorScheme) var scheme

    var body: some View {
        LinearGradient(
            colors: scheme == .dark
                ? [Color(red: 0.052, green: 0.070, blue: 0.125),
                   Color(red: 0.078, green: 0.105, blue: 0.180)]
                : [Color(red: 0.945, green: 0.952, blue: 0.970),
                   Color(red: 0.878, green: 0.898, blue: 0.935)],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

// MARK: - Kartu kaca

struct GlassCard: ViewModifier {
    var radius: CGFloat = 16
    var tint: Color? = nil
    /// Outline hanya untuk kartu yang dipilih/aktif; kartu biasa tanpa outline.
    var showStroke: Bool = true
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        // Bayangan diterapkan HANYA pada latar, bukan pada `content`.
        // `.shadow` pada view yang memuat Text menyuruh SwiftUI menggabungkan
        // glyph ke layer translusen → teks tampak kabur/ber-halo.
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.18 : 0.08), radius: 12, y: 5)
            )
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill((tint ?? .white).opacity(tint == nil ? 0.05 : 0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        tint == nil
                            ? Color.primary.opacity(scheme == .dark ? 0.09 : 0.07)
                            : Color.white.opacity(showStroke ? 0.14 : 0),
                        lineWidth: 1
                    )
            )
    }
}

extension View {
    func glassCard(radius: CGFloat = 18, tint: Color? = nil, showStroke: Bool = true) -> some View {
        modifier(GlassCard(radius: radius, tint: tint, showStroke: showStroke))
    }
}

// MARK: - Tombol ikon utilitas panel kanan

/// Tombol ikon ringkas untuk strip utilitas di panel kanan (tema, pengaturan,
/// aksi). Latar hanya muncul saat hover supaya strip tetap tenang.
struct UtilityIconButton: View {
    let systemImage: String
    let help: String
    var active: Bool = false
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(active ? .white : .primary.opacity(0.78))
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(fill)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Tile tipis selalu tampil: lima ikon terbaca sebagai satu baris tombol
    /// berukuran sama, bukan glyph lepas dengan berat optik berbeda.
    private var fill: Color {
        if active { return Color.accentColor }
        if hovering { return Color.primary.opacity(scheme == .dark ? 0.16 : 0.10) }
        return Color.primary.opacity(scheme == .dark ? 0.06 : 0.045)
    }
}

// MARK: - Tombol ikon toolbar ala desain

struct GlassIconButton: View {
    let systemImage: String?
    let imageName: String?
    let help: String
    let active: Bool
    let action: () -> Void

    init(systemImage: String? = nil, imageName: String? = nil, help: String, active: Bool = false, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.imageName = imageName
        self.help = help
        self.active = active
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Group {
                if let imageName = imageName {
                    Image(imageName)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 21, height: 21)
                } else {
                    Image(systemName: systemImage ?? "circle")
                        .font(.system(size: 15, weight: .medium))
                }
            }
            .foregroundColor(active ? .white : .primary)
            .frame(width: 38, height: 38)
            .contentShape(Circle())
            .background(
                (active ? Color.blue : Color.clear)
                    .opacity(active ? 1 : 0),
                in: Circle()
            )
            .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .overlay(Circle().strokeBorder(active ? Color.blue : Color.white.opacity(0.3), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
        .contentShape(Circle())
        .help(help + (active ? " (\(NSLocalizedString("common.active", value: "active", comment: "Suffix pada tooltip tombol aktif")))" : ""))
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Tile ikon file berwarna

func tileColor(for fileName: String) -> Color {
    let ext = (fileName as NSString).pathExtension.lowercased()
    switch ext {
    case "mp4", "mkv", "webm", "mov", "avi": return .blue
    case "mp3", "m4a", "opus", "flac", "wav", "aac", "ogg": return .pink
    case "png", "jpg", "jpeg", "gif", "webp", "heic": return .green
    case "zip", "rar", "7z", "tar", "gz", "dmg", "pkg", "iso": return .orange
    case "pdf", "doc", "docx", "txt", "md": return .red
    case "torrent", "magnet": return .purple
    default: return .blue
    }
}

struct FileTile: View {
    let fileName: String
    var size: CGFloat = 46
    var showPlayBadge: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(tileColor(for: fileName).gradient)
                .frame(width: size, height: size)
                .shadow(color: tileColor(for: fileName).opacity(0.4), radius: 6, y: 3)
            Image(systemName: iconForFile(fileName))
                .font(.system(size: (size * 0.44).rounded(.toNearestOrAwayFromZero), weight: .semibold))
                .foregroundColor(.white)
            if showPlayBadge {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: (size * 0.34).rounded(.toNearestOrAwayFromZero)))
                    .foregroundColor(.white)
                    .background(Circle().fill(.black.opacity(0.35)))
                    .offset(x: size * 0.28, y: size * 0.28)
            }
        }
    }
}

// MARK: - Bar progres kapsul

struct CapsuleProgressBar: View {
    var progress: Double
    var height: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.14))
                    .frame(height: height)
                Capsule()
                    .fill(Color.white.gradient)
                    .frame(width: max(0, geo.size.width * min(1, max(0, progress))), height: height)
                    .shadow(color: .white.opacity(0.5), radius: 3)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: progress)
            }
        }
        .frame(height: height)
        .accessibilityLabel(NSLocalizedString("detail.progress", value: "Progres", comment: ""))
        .accessibilityValue(String(format: "%.0f%%", progress * 100))
    }
}

// MARK: - Sparkline kecepatan (kurva halus Catmull-Rom)

struct SpeedSparkline: View {
    var samples: [Double]
    var color: Color = .white

    var body: some View {
        GeometryReader { geo in
            let pts = points(in: geo.size)
            ZStack {
                smoothPath(pts)
                    .stroke(color.opacity(0.9), lineWidth: 1.6)
                areaPath(pts, size: geo.size)
                    .fill(LinearGradient(colors: [color.opacity(0.45), color.opacity(0.05)], startPoint: .top, endPoint: .bottom))
            }
        }
    }

    private func points(in size: CGSize) -> [CGPoint] {
        let vals = normalized()
        guard !vals.isEmpty else { return [] }
        if vals.count == 1 {
            return [CGPoint(x: 0, y: size.height - vals[0] * size.height),
                    CGPoint(x: size.width, y: size.height - vals[0] * size.height)]
        }
        return vals.enumerated().map { i, v in
            CGPoint(x: size.width * CGFloat(i) / CGFloat(vals.count - 1),
                    y: size.height - v * size.height)
        }
    }

    /// Kurva Bezier kubik halus melalui semua titik (Catmull-Rom → Bezier).
    private func smoothPath(_ pts: [CGPoint]) -> Path {
        var path = Path()
        guard pts.count > 1 else { return path }
        path.move(to: pts[0])
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(0, i - 1)]
            let p1 = pts[i]
            let p2 = pts[i + 1]
            let p3 = pts[min(pts.count - 1, i + 2)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }

    private func normalized() -> [Double] {
        guard let maxV = samples.max(), maxV > 0 else { return samples.map { _ in 0 } }
        return samples.map { max(0.04, $0 / maxV) }
    }

    /// Area arsir di bawah kurva (kurva + tutup ke bawah).
    private func areaPath(_ pts: [CGPoint], size: CGSize) -> Path {
        var path = smoothPath(pts)
        if let first = pts.first, let last = pts.last {
            path.addLine(to: CGPoint(x: last.x, y: size.height))
            path.addLine(to: CGPoint(x: first.x, y: size.height))
            path.closeSubpath()
        }
        return path
    }
}

// MARK: - Waktu relatif (id/en)

/// Bahasa aktif aplikasi: pakai lokal bundle (mengikuti `AppleLanguages`
/// per-app yang diatur di Pengaturan), bukan `Locale.preferredLanguages`
/// mentah yang mengabaikan pilihan bahasa di dalam aplikasi.
private func appLanguagePrefix() -> String {
    if let bundled = Bundle.main.preferredLocalizations.first { return bundled }
    if let stored = UserDefaults.standard.array(forKey: "AppleLanguages") as? [String],
       let first = stored.first { return first }
    return Locale.preferredLanguages.first ?? "en"
}

func relativeTimeString(from date: Date) -> String {
    let isID = appLanguagePrefix().hasPrefix("id")
    let mins = max(0, Int(Date().timeIntervalSince(date) / 60))
    if mins < 1 { return isID ? "baru saja" : "just now" }
    if mins == 1 { return isID ? "1 menit yang lalu" : "1 minute ago" }
    if mins < 60 { return isID ? "\(mins) menit yang lalu" : "\(mins) minutes ago" }
    let hours = mins / 60
    if hours == 1 { return isID ? "1 jam yang lalu" : "1 hour ago" }
    if hours < 24 { return isID ? "\(hours) jam yang lalu" : "\(hours) hours ago" }
    let days = hours / 24
    if days == 1 { return isID ? "1 hari yang lalu" : "1 day ago" }
    return isID ? "\(days) hari yang lalu" : "\(days) days ago"
}

func itemSubtitleLine(_ item: DownloadItem) -> String {
    let size = formatBytes(item.totalBytes > 0 ? item.totalBytes : item.downloadedBytes)
    if item.status == .completed, let done = item.completedAt {
        return "\(size) • \(relativeTimeString(from: done))"
    }
    if item.status == .downloading {
        return "\(formatBytes(item.downloadedBytes)) / \(formatBytes(item.totalBytes)) • \(formatSpeed(item.speedBytesPerSec))"
    }
    if item.status == .paused {
        return "\(NSLocalizedString("status.paused", value: "Jeda", comment: "")) • \(size)"
    }
    if item.status == .failed {
        return item.errorMessage ?? NSLocalizedString("status.failed", value: "Gagal", comment: "")
    }
    return "\(NSLocalizedString("status.queued", value: "Menunggu", comment: "")) • \(size)"
}

// MARK: - Menu konteks opsional (dimatikan total saat mode pilih aktif)

struct OptionalContextMenu<MenuItems: View>: ViewModifier {
    let enabled: Bool
    @ViewBuilder let menuItems: () -> MenuItems

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.contextMenu(menuItems: menuItems)
        } else {
            content
        }
    }
}

extension View {
    func optionalContextMenu<MenuItems: View>(enabled: Bool,
                                             @ViewBuilder menuItems: @escaping () -> MenuItems) -> some View {
        modifier(OptionalContextMenu(enabled: enabled, menuItems: menuItems))
    }
}

// MARK: - Gaya tombol Getto: tanpa focus ring, tetap ada feedback tekan

/// Diminta produk: tombol tidak boleh menampilkan focus ring. Di macOS 13
/// ring sistem tidak bisa dimatikan lewat `ButtonStyle` saja, jadi selain
/// memakai style datar kita juga melepas fokus keyboard dari tombol.
/// Efeknya tombol tetap bisa diklik/diakses lewat VoiceOver, tetapi tidak
/// masuk rantai Tab dan tidak pernah menggambar ring.
struct FlatButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.62 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

extension View {
    /// Nama lama dipertahankan agar semua pemanggil tetap bekerja.
    func noFocusRing() -> some View {
        buttonStyle(FlatButtonStyle())
            .focusable(false)
    }
}
