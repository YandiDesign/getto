import SwiftUI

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
    @AppStorage("getto.appearance") private var appearance: String = "system"

    var body: some Scene {
        WindowGroup {
            MainWindowView(queue: queue, vm: listVM)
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
                openSettingsWindow()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                // Jangan autofocus kolom cari saat launch: aktif hanya saat diklik.
                // Sekali saja (kembali dari app lain tidak boleh mencuri fokus).
                // (Space setelah klik kartu harus Quick Look, bukan mengetik.)
                // Dijeda 0,5 dtk karena AppKit menetapkan fokus awal SETELAH become-key.
                if !clearedInitialFocus {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        if !clearedInitialFocus {
                            clearedInitialFocus = true
                            NSApp.keyWindow?.makeFirstResponder(nil)
                        }
                    }
                }
            }
            .onAppear {
                NotificationService.shared.requestAuthorization()
                // Flag hanya dimatikan SETELAH user mengakui di alert.
                if queue.settings.showFirstRunNotice { showFirstRun = true }
                Task { await queue.start() }
                // Repair manifest native host bila path/ID berubah (tanpa
                // menimpa ID ekstensi yang sudah dipasang user).
                NativeHostInstaller.repairIfNeeded()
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
        // Ukuran awal yang cukup untuk tiga kolom + pratinjau; pengguna tetap
        // bisa mengubahnya (state restoration menyimpan ukuran terakhir).
        .defaultSize(width: 1220, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(NSLocalizedString("menu.add", value: "Tambah Unduhan…", comment: "")) { showAdd = true }
                    .keyboardShortcut("n", modifiers: .command)
                Button(NSLocalizedString("menu.pasteAdd", value: "Tambah dari Clipboard", comment: "")) {
                    pasteLinkHotkey()
                }
                .keyboardShortcut("v", modifiers: .command)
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

        Settings {
            SettingsView(vm: settingsVM)
        }

        MenuBarExtra("Getto", systemImage: "arrow.down.circle") {
            MenuBarView(queue: queue)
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

    /// Pembuka Settings yang reliabel di macOS 13: selector scene Settings
    /// dengan fallback selector lama bila tidak di-handle.
    private func openSettingsWindow() {
        NSApp.activate(ignoringOtherApps: true)
        let modern = Selector(("showSettingsWindow:"))
        if !NSApp.sendAction(modern, to: nil, from: nil) {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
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

// MARK: - Layout adaptif jendela utama

/// Ukuran kolom dihitung dari lebar jendela dan skala UI pengguna, bukan
/// dipaksakan oleh NavigationSplitView (yang dulu membuat panel detail
/// melebar di layar besar dan menyusut jadi 74 px di layar kecil).
///
/// Tiga kolom SELALU tampil. Di jendela sempit sidebar berubah menjadi rail
/// ikon, sehingga panel kanan (Siap untuk diunduh / Tempel Link) tidak pernah
/// hilang dan kolom daftar tetap punya lebar baca yang layak.
private struct WindowMetrics {
    let width: CGFloat
    let height: CGFloat
    let railWidth: CGFloat
    let detailWidth: CGFloat
    let compactRail: Bool

    init(size: CGSize) {
        width = size.width
        height = size.height

        let raw = UserDefaults.standard.object(forKey: "getto.uiScale") as? Double ?? 1.0
        let scale = CGFloat(min(2.0, max(0.75, raw)))

        // Di bawah ambang ini label sidebar dikorbankan lebih dulu: ikon tetap
        // lengkap, sedangkan daftar dan panel kanan memakai ruangnya.
        compactRail = width < 1040
        railWidth = compactRail ? 74 : min(250, 208 + (scale - 1) * 42)

        // Panel kanan tumbuh bersama jendela, tetapi tidak pernah memeras
        // daftar di bawah lebar baca minimum.
        let preferred = min(440, max(264, width * 0.30 + (scale - 1) * 26))
        let listFloor: CGFloat = compactRail ? 430 : 520
        let available = width - railWidth - 2 - listFloor
        detailWidth = max(248, min(preferred, max(248, available)))
    }
}

/// Kerangka jendela: tiga kolom permanen. Sidebar menyusut menjadi rail ikon
/// pada lebar sempit, daftar fleksibel dengan lebar baca maksimum, dan panel
/// kanan selalu ada sebagai tempat aksi serta utilitas (tema, pengaturan).
private struct MainWindowView: View {
    @ObservedObject var queue: QueueManager
    @ObservedObject var vm: DownloadListViewModel

    private var selectedItem: DownloadItem? {
        queue.items.first(where: { $0.id == vm.selectedId })
            ?? queue.history.first(where: { $0.id == vm.selectedId })
    }

    var body: some View {
        GeometryReader { geo in
            let metrics = WindowMetrics(size: geo.size)
            HStack(spacing: 0) {
                SidebarView(selection: $vm.selection,
                            queue: queue,
                            compact: metrics.compactRail)
                    .frame(width: metrics.railWidth)

                columnDivider

                DownloadListView(queue: queue,
                                 vm: vm,
                                 selectedId: $vm.selectedId)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                columnDivider

                DetailPanel(item: selectedItem,
                            queue: queue,
                            compact: metrics.detailWidth < 300)
                    .frame(width: metrics.detailWidth)
            }
            .background(AppBackground())
            // Tombol bawaan (mis. tombol di sheet/popover yang belum memakai
            // noFocusRing) ikut gaya datar Getto, tanpa chrome sistem.
            .buttonStyle(FlatButtonStyle())
        }
        .frame(minWidth: 800, minHeight: 520)
    }

    private var columnDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(width: 1)
            .ignoresSafeArea()
    }
}
