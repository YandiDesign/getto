import SwiftUI
import AppKit

@main
struct GettoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var queue = QueueManager.shared
    @StateObject private var listVM = DownloadListViewModel.shared
    @StateObject private var settingsVM = SettingsViewModel()
    @State private var showAdd = false
    /// Teks yang dilewatkan ke AddDownloadSheet dari quick-paste / ⌘V / menu bar.
    @State private var addInitialText = ""
    @State private var showFirstRun = false
    @State private var clearedInitialFocus = false
    /// Pengaturan tampil sebagai halaman di dalam jendela yang sama.
    @State private var showSettings = false
    @AppStorage("getto.appearance") private var appearance: String = "system"

    var body: some Scene {
        // Scene `Window` (bukan WindowGroup): aplikasi ini memang satu jendela.
        Window("Getto", id: "main") {
            CompactRootView(queue: queue, vm: listVM,
                             settingsVM: settingsVM,
                             showSettings: $showSettings)
            .sheet(isPresented: $showAdd) {
                AddDownloadSheet(queue: queue, initialText: addInitialText)
            }
            .onOpenURL { URLRouter.handle($0) }
            .onDrop(of: [.fileURL, .plainText, .url], isTargeted: nil) { providers in
                handleDrop(providers: providers)
            }
            .onReceive(NotificationCenter.default.publisher(for: .gettoOpenAddSheet)) { note in
                // object = teks clipboard (bila ada); tetap buka sheet agar
                // video mendapat pratinjau & pilihan kualitas.
                addInitialText = note.object as? String ?? ""
                showAdd = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .gettoOpenSettings)) { _ in
                showSettings = true
            }
            .onAppear {
                NotificationService.shared.requestAuthorization()
                // Flag hanya dimatikan SETELAH user mengakui di alert.
                if queue.settings.showFirstRunNotice { showFirstRun = true }
                Task { await queue.start() }
                // Repair manifest native host melakukan I/O ke banyak folder
                // browser: jangan blokir main thread saat launch.
                Task.detached(priority: .utility) { NativeHostInstaller.repairIfNeeded() }
                // Bersihkan fokus awal SEKALI, di luar jalur event mouse.
                // Dulu ini dipanggil sinkron dari didBecomeKey saat mouse-down
                // pertama → re-layout besar tepat ketika drag dimulai.
                // Jangan autofocus kolom cari saat launch: aktif saat diklik.
                if !clearedInitialFocus {
                    clearedInitialFocus = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        guard let window = NSApp.keyWindow else { return }
                        // Jangan rebut fokus bila pengguna sudah mulai mengetik.
                        if window.firstResponder is NSTextView || window.firstResponder is NSControl { return }
                        window.makeFirstResponder(nil)
                    }
                }
            }
            .alert(NSLocalizedString("firstrun.title", value: "Tanggung jawab unduhan", comment: ""), isPresented: $showFirstRun) {
                Button(NSLocalizedString("firstrun.ok", value: "Mengerti", comment: ""), role: .cancel) {
                    queue.settings.showFirstRunNotice = false
                }
            } message: {
                Text(NSLocalizedString("firstrun.message", value: "Pastikan Anda memiliki hak untuk mengunduh konten dan mematuhi ketentuan layanan situs serta hukum hak cipta yang berlaku. Getto tidak menyertakan fitur melewati DRM dan tidak mengirim data ke pihak ketiga.", comment: ""))
            }
            .preferredColorScheme(appearanceScheme)
        }
        .windowStyle(.hiddenTitleBar)
        // Satu jendela kecil dan ringkas; pengguna tetap bisa mengubah ukurannya
        // (state restoration menyimpan ukuran terakhir).
        .defaultSize(width: 440, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(NSLocalizedString("menu.add", value: "Tambah Unduhan…", comment: "")) { showAdd = true }
                    .keyboardShortcut("n", modifiers: .command)
                Button(NSLocalizedString("menu.pasteAdd", value: "Tambah dari Clipboard", comment: "")) {
                    pasteLinkHotkey()
                }
                .keyboardShortcut("v", modifiers: .command)
            }
            // Scene Settings dihapus (aplikasi satu jendela); ⌘, membuka sheet.
            CommandGroup(replacing: .appSettings) {
                Button(NSLocalizedString("settings.title", value: "Pengaturan…", comment: "")) {
                    showSettings = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            // CommandGroupPlacement.find tidak tersedia di SDK macOS 13;
            // CommandMenu "Find" tetap menjadi item menu nyata dengan ⌘F.
            CommandMenu(NSLocalizedString("menu.find", value: "Find", comment: "")) {
                Button(NSLocalizedString("menu.find.search", value: "Cari…", comment: "")) {
                    NSApp.activate(ignoringOtherApps: true)
                    NotificationCenter.default.post(name: .gettoFocusSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
            }
            CommandMenu(NSLocalizedString("menu.downloads", value: "Unduhan", comment: "")) {
                Button(NSLocalizedString("menu.pauseAll", value: "Jeda Semua", comment: "")) { queue.pauseAll() }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                Button(NSLocalizedString("menu.resumeAll", value: "Lanjutkan Semua", comment: "")) { queue.resumeAll() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                Button(NSLocalizedString("menu.retryFailed", value: "Coba Ulang yang Gagal", comment: "")) { queue.retryAllFailed() }
                Divider()
                Toggle(NSLocalizedString("slowmode", value: "Mode lambat (1 KB/s)", comment: ""), isOn: $queue.slowMode)
                    .keyboardShortcut("l", modifiers: [.command, .option])
                Divider()
                Button(NSLocalizedString("menu.clearDone", value: "Hapus yang Selesai", comment: "")) { queue.clearCompleted() }
            }
            CommandGroup(after: .help) {
                Button(NSLocalizedString("settings.showLog", value: "Tampilkan Log", comment: "")) { Logger.revealLog() }
            }
        }
    }

    // MARK: - Aksi toolbar / commands

    /// ⌘V / quick-paste selalu membuka AddDownloadSheet (bukan addLinks
    /// langsung) agar video mendapat pratinjau dan pilihan kualitas.
    private func pasteLinkHotkey() {
        let urls = ClipboardService.urlsInClipboard()
        addInitialText = urls.isEmpty ? "" : urls.joined(separator: "\n")
        showAdd = true
    }

    private var appearanceScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    // MARK: - Drag & drop — semua lewat URLRouter (satu jalur parsing)

    /// Kembalikan true hanya bila ada provider yang benar-benar ditangani,
    /// supaya drop yang tidak cocok tidak terlihat "diterima" tanpa hasil.
    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var handled = false
        for p in providers {
            if p.hasItemConformingToTypeIdentifier("public.file-url") ||
                p.hasItemConformingToTypeIdentifier("public.url") {
                handled = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url = url else { return }
                    URLRouter.handle(url)
                }
            } else if p.hasItemConformingToTypeIdentifier("public.plain-text") {
                handled = true
                _ = p.loadObject(ofClass: String.self) { str, _ in
                    guard let str = str else { return }
                    URLRouter.handle(text: str)
                }
            }
        }
        return handled
    }
}

// MARK: - Kerangka jendela ringkas (satu kolom, satu jendela)

/// Tampilan utama versi ringkas: header aplikasi, bilah tambah cepat, ringkasan
/// kecepatan, chip filter, daftar unduhan, halaman info item, dan halaman
/// pengaturan — semuanya di satu jendela. Bilah navigasi bawah ada di kaki.
private struct CompactRootView: View {
    @ObservedObject var queue: QueueManager
    @ObservedObject var vm: DownloadListViewModel
    @ObservedObject var settingsVM: SettingsViewModel
    @Binding var showSettings: Bool
    @AppStorage("getto.appearance") private var appearance: String = "system"

    @State private var showCategories = false
    @State private var showAnalytics = false
    /// Item yang halaman info-nya dibuka lewat klik kanan → Info File.
    /// Sengaja terpisah dari `vm.selectedId`: klik biasa hanya memilih baris.
    @State private var infoItemId: UUID?

    private var infoItem: DownloadItem? {
        guard let id = infoItemId else { return nil }
        return queue.items.first(where: { $0.id == id })
            ?? queue.history.first(where: { $0.id == id })
    }

    private var showsInfo: Bool {
        infoItem != nil && !vm.selectionMode
    }

    var body: some View {
        VStack(spacing: 0) {
            CompactTopBar(queue: queue,
                          appearance: $appearance,
                          showSettings: $showSettings)

            if showSettings {
                CompactSettingsPage(vm: settingsVM) {
                    showSettings = false
                }
            } else if showsInfo, let item = infoItem {
                CompactDetailPage(item: item, queue: queue) {
                    infoItemId = nil
                }
            } else {
                CompactQuickAdd()
                CompactStatsStrip(queue: queue)
                CompactFilterBar(queue: queue, vm: vm)
                DownloadListView(queue: queue, vm: vm, selectedId: $vm.selectedId)
            }

            CompactBottomBar(queue: queue,
                             vm: vm,
                             showCategories: $showCategories,
                             showAnalytics: $showAnalytics,
                             showSettings: $showSettings,
                             infoVisible: showsInfo,
                             clearInfo: { infoItemId = nil })
        }
        .background(AppBackground())
        .buttonStyle(FlatButtonStyle())
        .frame(minWidth: 380, idealWidth: 440, minHeight: 520, idealHeight: 720)
        .onReceive(NotificationCenter.default.publisher(for: .gettoShowInfo)) { note in
            guard let id = note.object as? UUID else { return }
            showSettings = false
            infoItemId = id
        }
        .onChange(of: showSettings) { on in
            if on { infoItemId = nil }
        }
    }
}

// MARK: - Halaman pengaturan di dalam jendela

private struct CompactSettingsPage: View {
    @ObservedObject var vm: SettingsViewModel
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text(NSLocalizedString("common.back", value: "Kembali", comment: ""))
                            .font(gettoFont(11.5, weight: .semibold))
                    }
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .noFocusRing()

                Text(NSLocalizedString("settings.title", value: "Pengaturan", comment: ""))
                    .font(gettoFont(11.5, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)

            SettingsView(vm: vm)
        }
    }
}

// MARK: - Header atas

private struct CompactTopBar: View {
    @ObservedObject var queue: QueueManager
    @Binding var appearance: String
    @Binding var showSettings: Bool
    @State private var showActions = false

    private var totalSpeed: Int64 {
        queue.items.filter { $0.status == .downloading }
            .reduce(Int64(0)) { $0 + $1.speedBytesPerSec }
    }

    var body: some View {
        HStack(spacing: 9) {
            logo
            VStack(alignment: .leading, spacing: 0) {
                Text("Getto")
                    .font(gettoFont(17, weight: .bold, design: .rounded))
                    .lineLimit(1)
                Text("DOWNLOAD MANAGER")
                    .font(gettoFont(8.5, weight: .semibold))
                    .tracking(1.1)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            speedPill
            menu
        }
        .padding(.horizontal, 12)
        .padding(.top, 28)
        .padding(.bottom, 8)
    }

    /// Logo aplikasi tidak diubah: kotak biru bergradien dengan panah unduh.
    private var logo: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.blue.gradient)
                .frame(width: 34, height: 34)
                .shadow(color: Color.blue.opacity(0.38), radius: 7, y: 3)
            Image(systemName: "arrow.down.to.line")
                .font(gettoFont(16, weight: .bold))
                .foregroundColor(.white)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Getto")
    }

    private var speedPill: some View {
        HStack(spacing: 5) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.accentColor)
            Text(formatSpeed(totalSpeed))
                .font(gettoFont(10.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(Capsule().fill(Color.primary.opacity(0.055)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Kecepatan: \(formatSpeed(totalSpeed))")
    }

    /// Popover biasa, bukan `Menu`: tombol `Menu` bawaan selalu menggambar
    /// focus ring sistem yang tidak bisa dimatikan lewat ButtonStyle.
    private var menu: some View {
        Button { showActions.toggle() } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.primary.opacity(0.78))
                .frame(width: 30, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .popover(isPresented: $showActions, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                // Semua dibungkus Group: ViewBuilder hanya menerima 10 view.
                Group {
                    actionRow("plus", NSLocalizedString("menu.add", value: "Tambah Unduhan…", comment: "")) {
                        NotificationCenter.default.post(name: .gettoOpenAddSheet, object: nil)
                    }
                    actionRow("link", NSLocalizedString("menubar.paste", value: "Tempel link…", comment: "")) {
                        postPaste()
                    }
                }
                Divider().padding(.vertical, 3)
                Group {
                    actionRow("pause.fill", NSLocalizedString("menu.pauseAll", value: "Jeda Semua", comment: "")) {
                        queue.pauseAll()
                    }
                    actionRow("play.fill", NSLocalizedString("menu.resumeAll", value: "Lanjutkan Semua", comment: "")) {
                        queue.resumeAll()
                    }
                    actionRow("arrow.clockwise", NSLocalizedString("menu.retryFailed", value: "Coba Ulang yang Gagal", comment: "")) {
                        queue.retryAllFailed()
                    }
                    actionRow("checkmark.circle", NSLocalizedString("menu.clearDone", value: "Hapus yang Selesai", comment: "")) {
                        queue.clearCompleted()
                    }
                }
                Divider().padding(.vertical, 3)
                Group {
                    Toggle(NSLocalizedString("slowmode", value: "Mode lambat (1 KB/s)", comment: ""),
                           isOn: $queue.slowMode)
                    Toggle(NSLocalizedString("shutdown.toggle", value: "Matikan otomatis saat selesai", comment: ""),
                           isOn: Binding(get: { queue.settings.shutdownWhenDone },
                                         set: { queue.settings.shutdownWhenDone = $0 }))
                }
                .font(gettoFont(12.5))
                .toggleStyle(.checkbox)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                Divider().padding(.vertical, 3)
                Group {
                    actionRow("circle.lefthalf.filled", appearanceLabel) { cycleAppearance() }
                    actionRow("gearshape", NSLocalizedString("settings.title", value: "Pengaturan…", comment: "")) {
                        showSettings = true
                    }
                    actionRow("folder", NSLocalizedString("menubar.folder", value: "Buka Folder Unduhan", comment: "")) {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: queue.settings.downloadDirectory)
                    }
                    actionRow("doc.text.magnifyingglass", NSLocalizedString("settings.showLog", value: "Tampilkan Log", comment: "")) {
                        Logger.revealLog()
                    }
                }
            }
            .padding(8)
            .frame(minWidth: 230)
        }
        .help(NSLocalizedString("toolbar.more", value: "Aksi unduhan", comment: ""))
        .accessibilityLabel(NSLocalizedString("toolbar.more", value: "Aksi unduhan", comment: ""))
    }

    private func actionRow(_ icon: String, _ title: String,
                           action: @escaping () -> Void) -> some View {
        Button {
            showActions = false
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(gettoFont(12.5))
                .foregroundColor(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
    }

    private var appearanceLabel: String {
        switch appearance {
        case "light": return NSLocalizedString("appearance.light", value: "Tampilan: Terang", comment: "")
        case "dark": return NSLocalizedString("appearance.dark", value: "Tampilan: Gelap", comment: "")
        default: return NSLocalizedString("appearance.system", value: "Tampilan: Sistem", comment: "")
        }
    }

    private func cycleAppearance() {
        switch appearance {
        case "system": appearance = "light"
        case "light": appearance = "dark"
        default: appearance = "system"
        }
    }

    private func postPaste() {
        let urls = ClipboardService.urlsInClipboard()
        NotificationCenter.default.post(name: .gettoOpenAddSheet,
                                        object: urls.isEmpty ? nil : urls.joined(separator: "\n"))
    }
}

// MARK: - Bilah tambah cepat

private struct CompactQuickAdd: View {
    var body: some View {
        Button {
            // Sheet Tambah membaca clipboard sendiri; buka tanpa teks awal.
            NotificationCenter.default.post(name: .gettoOpenAddSheet, object: nil)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                Text(NSLocalizedString("quick.paste", value: "Tempel link atau cari…", comment: ""))
                    .font(gettoFont(12))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                    Text(NSLocalizedString("quick.add", value: "Tambah", comment: ""))
                        .font(gettoFont(11.5, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule().fill(Color.accentColor.gradient))
            }
            .padding(.leading, 12)
            .padding(.trailing, 5)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .help(NSLocalizedString("menu.add", value: "Tambah Unduhan…", comment: ""))
        .accessibilityLabel(NSLocalizedString("menu.add", value: "Tambah Unduhan…", comment: ""))
    }
}

// MARK: - Ringkasan kecepatan (kartu besar dengan grafik)

private struct CompactStatsStrip: View {
    @ObservedObject var queue: QueueManager

    private var active: [DownloadItem] {
        queue.items.filter { $0.status == .downloading }
    }

    private var totalSpeed: Int64 {
        active.reduce(Int64(0)) { $0 + $1.speedBytesPerSec }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(NSLocalizedString("stats.active", value: "Aktif", comment: ""))
                    .font(gettoFont(9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Text(active.isEmpty
                     ? NSLocalizedString("stats.none", value: "Tidak ada", comment: "")
                     : "\(active.count) \(NSLocalizedString("stats.files", value: "berkas", comment: ""))")
                    .font(gettoFont(12, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(formatSpeed(totalSpeed))
                    .font(gettoFont(10, weight: .medium, design: .rounded))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(width: 82, alignment: .leading)

            // Grafik kecepatan adalah isi utama kartu ini: beri ruang tinggi
            // penuh, bukan ikon kecil di ujung baris.
            SpeedSparkline(samples: queue.speedHistory, color: .accentColor)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .opacity(active.isEmpty ? 0.35 : 1)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassCard(radius: 14, showStroke: false)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

// MARK: - Chip filter (menggantikan sidebar)

private struct FilterEntry: Identifiable {
    let sel: SidebarSelection
    let title: String
    var id: SidebarSelection { sel }
}

private struct CompactFilterBar: View {
    @ObservedObject var queue: QueueManager
    @ObservedObject var vm: DownloadListViewModel

    private let entries: [FilterEntry] = [
        FilterEntry(sel: .all, title: NSLocalizedString("sidebar.all", value: "Semua", comment: "")),
        FilterEntry(sel: .active, title: NSLocalizedString("sidebar.active", value: "Aktif", comment: "")),
        FilterEntry(sel: .queued, title: NSLocalizedString("sidebar.queued", value: "Antrean", comment: "")),
        FilterEntry(sel: .completed, title: NSLocalizedString("sidebar.done", value: "Selesai", comment: "")),
        FilterEntry(sel: .failed, title: NSLocalizedString("sidebar.failed", value: "Gagal", comment: "")),
        FilterEntry(sel: .torrents, title: NSLocalizedString("sidebar.torrent", value: "Torrent", comment: "")),
        FilterEntry(sel: .media, title: NSLocalizedString("sidebar.media", value: "Media", comment: "")),
        FilterEntry(sel: .history, title: NSLocalizedString("sidebar.history", value: "Riwayat", comment: "")),
    ]

    var body: some View {
        let counts = gettoCounts(queue)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(entries) { entry in
                    FilterChipView(title: entry.title,
                                   count: counts[entry.sel] ?? 0,
                                   selected: vm.selection == entry.sel) {
                        vm.selection = entry.sel
                        vm.selectedId = nil
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.bottom, 6)
    }
}

private struct FilterChipView: View {
    let title: String
    let count: Int
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                if count > 0 {
                    Text("\(count)")
                        .opacity(0.75)
                        .monospacedDigit()
                }
            }
            .font(gettoFont(11, weight: selected ? .semibold : .regular))
            .foregroundColor(selected ? .white : .primary.opacity(0.8))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 26)
            // Polos: tanpa gradien. Terpilih = biru solid, lainnya abu netral.
            .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.06)))
            .overlay(Capsule().strokeBorder(selected ? Color.clear
                                                    : Color.primary.opacity(0.08), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .accessibilityLabel(count > 0 ? "\(title), \(count)" : title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Halaman detail item

private struct CompactDetailPage: View {
    let item: DownloadItem
    @ObservedObject var queue: QueueManager
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text(NSLocalizedString("common.back", value: "Kembali", comment: ""))
                            .font(gettoFont(11.5, weight: .semibold))
                    }
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .noFocusRing()

                Text(item.fileName)
                    .font(gettoFont(11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)

            DetailPanel(item: item, queue: queue, compact: true)
        }
    }
}

// MARK: - Bilah navigasi bawah

private struct CompactBottomBar: View {
    @ObservedObject var queue: QueueManager
    @ObservedObject var vm: DownloadListViewModel
    @Binding var showCategories: Bool
    @Binding var showAnalytics: Bool
    @Binding var showSettings: Bool
    let infoVisible: Bool
    let clearInfo: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            tabButton(icon: "arrow.down.circle",
                      title: NSLocalizedString("tab.downloads", value: "Unduhan", comment: ""),
                      active: !infoVisible && !showSettings) {
                // Menu Unduhan selalu menuju "All Downloads".
                showSettings = false
                clearInfo()
                vm.selection = .all
            }
            tabButton(icon: "folder",
                      title: NSLocalizedString("tab.categories", value: "Kategori", comment: ""),
                      active: showCategories) {
                showCategories.toggle()
            }
            .popover(isPresented: $showCategories, arrowEdge: .top) {
                CompactCategoriesPopover(queue: queue, vm: vm) {
                    showCategories = false
                    showSettings = false
                }
            }
            tabButton(icon: "chart.line.uptrend.xyaxis",
                      title: NSLocalizedString("tab.analytics", value: "Statistik", comment: ""),
                      active: showAnalytics) {
                showAnalytics.toggle()
            }
            .popover(isPresented: $showAnalytics, arrowEdge: .top) {
                CompactAnalyticsPopover(queue: queue)
            }
            tabButton(icon: "gearshape",
                      title: NSLocalizedString("tab.settings", value: "Pengaturan", comment: ""),
                      active: showSettings) {
                showSettings = true
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 5)
        .padding(.bottom, 7)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
        }
    }

    private func tabButton(icon: String, title: String, active: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                Text(title)
                    .font(gettoFont(9.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundColor(active ? .accentColor : .secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Popover kategori

private struct CompactCategoriesPopover: View {
    @ObservedObject var queue: QueueManager
    @ObservedObject var vm: DownloadListViewModel
    let dismiss: () -> Void

    private let categories: [FilterEntry] = [
        FilterEntry(sel: .documents, title: NSLocalizedString("cat.documents", value: "Dokumen", comment: "")),
        FilterEntry(sel: .archives, title: NSLocalizedString("cat.archives", value: "Arsip", comment: "")),
        FilterEntry(sel: .images, title: NSLocalizedString("cat.images", value: "Gambar", comment: "")),
        FilterEntry(sel: .music, title: NSLocalizedString("cat.music", value: "Musik", comment: "")),
        FilterEntry(sel: .videos, title: NSLocalizedString("cat.videos", value: "Video", comment: "")),
        FilterEntry(sel: .apps, title: NSLocalizedString("cat.apps", value: "Aplikasi", comment: "")),
    ]

    private let icons: [SidebarSelection: String] = [
        .documents: "folder", .archives: "archivebox", .images: "photo",
        .music: "music.note", .videos: "film", .apps: "app.badge",
        .history: "clock.arrow.circlepath",
    ]

    var body: some View {
        let counts = gettoCounts(queue)
        VStack(alignment: .leading, spacing: 2) {
            Text(NSLocalizedString("sidebar.section.categories", value: "Kategori", comment: ""))
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 4)
            ForEach(categories) { entry in
                row(entry, count: counts[entry.sel] ?? 0)
            }
            Divider().padding(.vertical, 4)
            row(FilterEntry(sel: .history, title: NSLocalizedString("sidebar.history", value: "Riwayat", comment: "")),
                count: counts[.history] ?? 0)
        }
        .padding(8)
        .frame(minWidth: 220)
    }

    private func row(_ entry: FilterEntry, count: Int) -> some View {
        Button {
            vm.selection = entry.sel
            vm.selectedId = nil
            dismiss()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icons[entry.sel] ?? "folder")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: 18)
                Text(entry.title)
                    .font(gettoFont(12))
                    .foregroundColor(.primary)
                Spacer(minLength: 8)
                if count > 0 {
                    Text("\(count)")
                        .font(gettoFont(10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(vm.selection == entry.sel ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .accessibilityLabel(count > 0 ? "\(entry.title), \(count)" : entry.title)
    }
}

// MARK: - Popover statistik / aktivitas

private struct CompactAnalyticsPopover: View {
    @ObservedObject var queue: QueueManager

    private var active: [DownloadItem] {
        queue.items.filter { $0.status == .downloading }
    }

    private var totalSpeed: Int64 {
        active.reduce(Int64(0)) { $0 + $1.speedBytesPerSec }
    }

    private var aggregateProgress: Double {
        let targets = queue.items.filter { $0.status == .downloading || $0.status == .queued }
        let total = targets.reduce(Int64(0)) { $0 + max($1.totalBytes, $1.downloadedBytes) }
        guard total > 0 else { return 0 }
        let done = targets.reduce(Int64(0)) { $0 + $1.downloadedBytes }
        return min(1, max(0, Double(done) / Double(total)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(formatSpeed(totalSpeed))
                    .font(gettoFont(18, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("\(active.count) \(NSLocalizedString("menubar.active", value: "aktif", comment: ""))")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer(minLength: 8)
                if queue.slowMode {
                    Text("🐢")
                        .accessibilityLabel(NSLocalizedString("slowmode", value: "Mode lambat", comment: ""))
                }
            }
            SpeedSparkline(samples: queue.speedHistory, color: .accentColor)
                .frame(height: 36)
                .accessibilityHidden(true)
            ProgressView(value: aggregateProgress)
                .tint(.accentColor)
                .accessibilityLabel(NSLocalizedString("detail.progress", value: "Progres", comment: ""))
                .accessibilityValue(String(format: "%.0f%%", aggregateProgress * 100))

            if active.isEmpty {
                Text(NSLocalizedString("menubar.noActive", value: "Tidak ada unduhan aktif", comment: ""))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Divider()
                ForEach(active.prefix(4)) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.fileName)
                            .font(gettoFont(11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        ProgressView(value: item.progress)
                            .frame(maxWidth: .infinity)
                        HStack(spacing: 10) {
                            Button(NSLocalizedString("menu.pause", value: "Pause", comment: "")) {
                                queue.pause(item)
                            }
                            .noFocusRing()
                            Button(NSLocalizedString("menubar.reveal", value: "Tampilkan di Finder", comment: "")) {
                                NSWorkspace.shared.selectFile(item.destinationPath,
                                    inFileViewerRootedAtPath: (item.destinationPath as NSString).deletingLastPathComponent)
                            }
                            .noFocusRing()
                            Spacer(minLength: 0)
                            Text("\(Int(item.progress * 100))%")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        }
                        .font(.caption2)
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()
            HStack(spacing: 8) {
                Button(NSLocalizedString("menu.pauseAll", value: "Jeda Semua", comment: "")) { queue.pauseAll() }
                    .noFocusRing()
                Button(NSLocalizedString("menu.resumeAll", value: "Lanjutkan Semua", comment: "")) { queue.resumeAll() }
                    .noFocusRing()
                Spacer(minLength: 0)
            }
            .font(.caption)

            HStack(spacing: 8) {
                Button(NSLocalizedString("menubar.folder", value: "Buka Folder Unduhan", comment: "")) {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: queue.settings.downloadDirectory)
                }
                .noFocusRing()
                Spacer(minLength: 0)
                Toggle(NSLocalizedString("slowmode.short", value: "Lambat", comment: ""), isOn: $queue.slowMode)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
            .font(.caption)
        }
        .padding(12)
        .frame(minWidth: 270)
    }
}

// MARK: - Penghitung badge (satu lintasan)

extension Notification.Name {
    /// Klik kanan → Info File: buka halaman info item di jendela utama.
    static let gettoShowInfo = Notification.Name("getto.showInfo")
}

@MainActor
private func gettoCounts(_ queue: QueueManager) -> [SidebarSelection: Int] {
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
