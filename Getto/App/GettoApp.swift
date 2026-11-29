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
    @State private var detailVisible = true
    @State private var showFirstRun = false
    @State private var clearedInitialFocus = false
    @State private var showShutdownConfirm = false
    @AppStorage("getto.appearance") private var appearance: String = "system"

    var body: some Scene {
        WindowGroup {
            NavigationSplitView {
                SidebarView(selection: $listVM.selection, queue: queue)
                    .navigationSplitViewColumnWidth(min: 200, ideal: 228, max: 270)
            } content: {
                ZStack {
                    AppBackground()
                    DownloadListView(queue: queue, vm: listVM, selectedId: $listVM.selectedId, detailVisible: $detailVisible)
                }
                .navigationSplitViewColumnWidth(min: 300, ideal: 360)
            } detail: {
                ZStack {
                    if detailVisible { AppBackground() }
                    if detailVisible {
                        DetailPanel(item: queue.items.first(where: { $0.id == listVM.selectedId })
                                        ?? queue.history.first(where: { $0.id == listVM.selectedId }),
                                    queue: queue, showAdd: $showAdd)
                            .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 420)
                    }
                }
            }
            // Toolbar asli: tetap tersedia walau panel detail disembunyikan.
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        NotificationCenter.default.post(name: .gettoOpenAddSheet, object: nil)
                    } label: {
                        Label(NSLocalizedString("menu.add", value: "Tambah Unduhan…", comment: ""), systemImage: "plus")
                    }
                    .help(NSLocalizedString("menu.add", value: "Tambah Unduhan…", comment: ""))
                    .accessibilityLabel(NSLocalizedString("menu.add", value: "Tambah Unduhan…", comment: ""))

                    Button { pasteLinkHotkey() } label: {
                        Label(NSLocalizedString("quickpaste", value: "Tempel link dari clipboard", comment: ""), systemImage: "link")
                    }
                    .help(NSLocalizedString("quickpaste", value: "Tempel link dari clipboard", comment: ""))

                    Menu {
                        Button(NSLocalizedString("menu.pauseAll", value: "Jeda Semua", comment: "")) { queue.pauseAll() }
                        Button(NSLocalizedString("menu.resumeAll", value: "Lanjutkan Semua", comment: "")) { queue.resumeAll() }
                        Divider()
                        Button(NSLocalizedString("menu.clearDone", value: "Hapus yang Selesai", comment: "")) { queue.clearCompleted() }
                        Toggle(NSLocalizedString("slowmode", value: "Mode lambat (1 KB/s)", comment: ""), isOn: $queue.slowMode)
                        Toggle(NSLocalizedString("shutdown.toggle", value: "Matikan otomatis saat selesai", comment: ""), isOn: Binding(
                            get: { queue.settings.shutdownWhenDone },
                            set: { on in
                                if on { showShutdownConfirm = true }
                                else { queue.settings.shutdownWhenDone = false }
                            }))
                    } label: {
                        Label(NSLocalizedString("toolbar.more", value: "Aksi unduhan", comment: ""), systemImage: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)

                    Button { cycleAppearance() } label: {
                        Label(NSLocalizedString("appearance.title", value: "Tampilan", comment: ""), systemImage: appearanceIcon)
                    }
                    .help(NSLocalizedString("appearance.title", value: "Tampilan", comment: ""))

                    Button {
                        NotificationCenter.default.post(name: .gettoOpenSettings, object: nil)
                    } label: {
                        Label(NSLocalizedString("settings.title", value: "Pengaturan", comment: ""), systemImage: "gear")
                    }
                    .help(NSLocalizedString("settings.title", value: "Pengaturan", comment: ""))
                }
            }
            .sheet(isPresented: $showAdd) {
                AddDownloadSheet(queue: queue, initialText: addInitialText)
            }
            .onOpenURL { URLRouter.handle($0) }
            .onDrop(of: [.fileURL, .plainText, .url], isTargeted: nil) { providers in
                handleDrop(providers: providers)
                return true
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
            .alert(NSLocalizedString("shutdown.confirm.title", value: "Matikan komputer setelah selesai?", comment: ""), isPresented: $showShutdownConfirm) {
                Button(NSLocalizedString("common.cancel", value: "Batal", comment: ""), role: .cancel) {}
                Button(NSLocalizedString("shutdown.confirm.arm", value: "Aktifkan", comment: "")) {
                    queue.settings.shutdownWhenDone = true
                }
            } message: {
                Text(NSLocalizedString("shutdown.confirm.message", value: "Komputer akan dimatikan 60 detik setelah semua unduhan selesai. Tambahkan unduhan baru untuk membatalkan.", comment: ""))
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
        .defaultSize(width: 1180, height: 760)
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
                Divider()
                Toggle(NSLocalizedString("slowmode", value: "Mode lambat (1 KB/s)", comment: ""), isOn: $queue.slowMode)
                    .keyboardShortcut("l", modifiers: [.command, .option])
                Divider()
                Button(NSLocalizedString("menu.clearDone", value: "Hapus yang Selesai", comment: "")) { queue.clearCompleted() }
                Toggle(NSLocalizedString("menu.showDetail", value: "Tampilkan Panel Detail", comment: ""), isOn: $detailVisible)
                    .keyboardShortcut("d", modifiers: [.command, .shift])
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

    private var appearanceIcon: String {
        switch appearance {
        case "light": return "sun.max.fill"
        case "dark": return "moon.fill"
        default: return "circle.lefthalf.filled"
        }
    }

    private func cycleAppearance() {
        switch appearance {
        case "system": appearance = "light"
        case "light": appearance = "dark"
        default: appearance = "system"
        }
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

    private func handleDrop(providers: [NSItemProvider]) {
        for p in providers {
            if p.hasItemConformingToTypeIdentifier("public.file-url") ||
                p.hasItemConformingToTypeIdentifier("public.url") {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url = url else { return }
                    URLRouter.handle(url)
                }
            } else if p.hasItemConformingToTypeIdentifier("public.plain-text") {
                _ = p.loadObject(ofClass: String.self) { str, _ in
                    guard let str = str else { return }
                    URLRouter.handle(text: str)
                }
            }
        }
    }
}
