import SwiftUI
import AppKit

// MARK: - Palet Getto: satu ramp netral ink-graphite + satu aksen

/// Warna adaptif terang/gelap tanpa bergantung pada skema di call site.
private func gettoColor(dark: NSColor, light: NSColor) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    })
}

extension Color {
    /// Latar jendela.
    static let gettoBackground = gettoColor(
        dark: NSColor(srgbRed: 0.063, green: 0.067, blue: 0.075, alpha: 1),
        light: NSColor(srgbRed: 0.961, green: 0.965, blue: 0.973, alpha: 1))
    /// Permukaan kartu dan panel.
    static let gettoSurface = gettoColor(
        dark: NSColor(srgbRed: 0.086, green: 0.094, blue: 0.110, alpha: 1),
        light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    /// Permukaan naik: kontrol aktif, input, tile.
    static let gettoRaised = gettoColor(
        dark: NSColor(srgbRed: 0.118, green: 0.129, blue: 0.149, alpha: 1),
        light: NSColor(srgbRed: 0.929, green: 0.937, blue: 0.949, alpha: 1))
    /// Teks meta dan ikon sekunder.
    static let gettoMuted = gettoColor(
        dark: NSColor(srgbRed: 0.522, green: 0.545, blue: 0.580, alpha: 1),
        light: NSColor(srgbRed: 0.431, green: 0.455, blue: 0.490, alpha: 1))
    /// Satu-satunya aksen. Biru Getto, dipakai jarang.
    static let gettoAccent = gettoColor(
        dark: NSColor(srgbRed: 0.298, green: 0.553, blue: 1, alpha: 1),
        light: NSColor(srgbRed: 0.114, green: 0.357, blue: 0.839, alpha: 1))
    /// Semantik: hanya untuk makna.
    static let gettoPositive = gettoColor(
        dark: NSColor(srgbRed: 0.298, green: 0.765, blue: 0.541, alpha: 1),
        light: NSColor(srgbRed: 0.082, green: 0.502, blue: 0.239, alpha: 1))
    static let gettoNegative = gettoColor(
        dark: NSColor(srgbRed: 0.898, green: 0.282, blue: 0.302, alpha: 1),
        light: NSColor(srgbRed: 0.788, green: 0.165, blue: 0.165, alpha: 1))

    /// Garis rambut netral.
    static var gettoHairline: Color { Color.primary.opacity(0.08) }
}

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

// MARK: - Latar jendela

/// Permukaan netral yang tenang. Tanpa gradien antar-hue dan tanpa warna di
/// latar: isi layar yang membawa warna.
struct AppBackground: View {
    var body: some View {
        Color.gettoBackground
            .ignoresSafeArea()
    }
}

// MARK: - Kartu

struct GlassCard: ViewModifier {
    var radius: CGFloat = 12
    var tint: Color? = nil
    /// Outline hanya untuk kartu yang dipilih/aktif.
    var showStroke: Bool = true

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.gettoSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(stroke, lineWidth: 1)
            )
    }

    /// Kedalaman datang dari permukaan dan garis rambut, bukan bayangan.
    private var stroke: Color {
        guard let tint else { return Color.gettoHairline }
        return showStroke ? tint.opacity(0.55) : Color.clear
    }
}

extension View {
    func glassCard(radius: CGFloat = 12, tint: Color? = nil, showStroke: Bool = true) -> some View {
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

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(active ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(fill)
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Hanya keadaan aktif dan hover yang punya permukaan; sisanya tenang.
    private var fill: Color {
        if active { return Color.gettoRaised }
        if hovering { return Color.primary.opacity(0.06) }
        return .clear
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
            .foregroundColor(active ? .primary : .secondary)
            .frame(width: 32, height: 32)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? Color.gettoRaised : Color.gettoSurface)
            )
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.gettoHairline, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .help(help + (active ? " (\(NSLocalizedString("common.active", value: "active", comment: "Suffix pada tooltip tombol aktif")))" : ""))
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Tile ikon file

/// Glyph monokrom di atas permukaan netral. Jenis berkas dibaca dari ikonnya,
/// bukan dari warna, sehingga daftar tetap tenang.
struct FileTile: View {
    let fileName: String
    var size: CGFloat = 40

    var body: some View {
        RoundedRectangle(cornerRadius: min(10, size * 0.28), style: .continuous)
            .fill(Color.gettoRaised)
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: min(10, size * 0.28), style: .continuous)
                    .strokeBorder(Color.gettoHairline, lineWidth: 1)
            )
            .overlay(
                Image(systemName: iconForFile(fileName))
                    .font(.system(size: (size * 0.42).rounded(.toNearestOrAwayFromZero), weight: .regular))
                    .foregroundColor(.secondary)
            )
            .accessibilityHidden(true)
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
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: height)
                Capsule()
                    .fill(Color.gettoAccent)
                    .frame(width: geo.size.width, height: height)
                    // Animasi transform, bukan lebar: tetap mulus di perangkat lemah.
                    .scaleEffect(x: min(1, max(0, progress)), anchor: .leading)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: progress)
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
                areaPath(pts, size: geo.size)
                    .fill(color.opacity(0.10))
                smoothPath(pts)
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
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

struct FlatButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.62 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

extension View {
    /// Batasi ke tombol agar kolom teks tetap bisa menerima fokus.
    @ViewBuilder
    func noFocusRing() -> some View {
        let button = buttonStyle(FlatButtonStyle())
        #if compiler(>=5.9)
        if #available(macOS 14, *) {
            button.focusEffectDisabled()
        } else {
            button.focusable(false)
        }
        #else
        button.focusable(false)
        #endif
    }
}
