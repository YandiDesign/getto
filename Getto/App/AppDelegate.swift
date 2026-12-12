import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?
    private var didPrepareWindow = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Daftarkan handler AppleEvent untuk scheme getto: & magnet: (cadangan selain SwiftUI onOpenURL)
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURLEvent(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        // Selesaikan kerja malas AppKit SEBELUM interaksi pertama, tepat setelah
        // jendela benar-benar menggambar frame pertamanya (bukan lewat timer
        // tebak-tebakan seperti sebelumnya). Tidak menggeser jendela.
        // Selector-based (bukan closure @Sendable): NSWindow dan self adalah
        // MainActor-bound, dan notifikasi AppKit diposting di main thread.
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidUpdate(_:)),
            name: NSWindow.didUpdateNotification, object: nil)
        // Space → Quick Look; Escape → tutup detail (via KeyHandler).
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let vm = DownloadListViewModel.shared
            // Riwayat juga harus bisa di-Quick Look; item selesai pindah ke history.
            let item = QueueManager.shared.items.first(where: { $0.id == vm.selectedId })
                ?? QueueManager.shared.history.first(where: { $0.id == vm.selectedId })
            let responder = NSApp.keyWindow?.firstResponder
            let inText = (responder is NSTextView) || (responder is NSControl)
            let keyWindow = NSApp.keyWindow
            // Popover (filter/urutkan) adalah jendela terpisah, bukan sheet.
            // Tanpa deteksi ini Esc "menghapus seleksi" dan popover tidak menutup.
            let popoverOpen = NSApp.windows.contains {
                $0.isVisible && String(describing: type(of: $0)).lowercased().contains("popover")
            }
            // Saat sheet tampil, keyWindow adalah jendela sheet itu sendiri,
            // jadi harus dicek sheetParent-nya juga (hanya attachedSheet tidak
            // cukup — kalau tidak, Esc dianggap untuk list dan isinya hilang).
            let sheetOpen = (keyWindow?.attachedSheet != nil) || (keyWindow?.sheetParent != nil)
                || popoverOpen
            let cmd = event.modifierFlags.contains(.command)
            // ⌘A saat mode pilih → pilih semua yang terlihat di daftar.
            // Jangan rebut ⌘A bila fokus ada di kolom teks (field harus bisa
            // Select All seperti biasa). `charactersIgnoringModifiers` dipakai
            // supaya tidak bergantung pada ANSI keyCode keyboard layout.
            let selectAllKey = event.charactersIgnoringModifiers?.lowercased() == "a"
            if vm.selectionMode, cmd, selectAllKey, !event.modifierFlags.contains(.option),
               !inText, !sheetOpen {
                // Samakan dengan daftar yang benar-benar terlihat (filter lanjutan).
                let list = vm.filteredAdvanced(QueueManager.shared.items)
                vm.setAllChecked(!vm.allChecked(in: list), in: list)
                return nil
            }
            // Enter → buka halaman detail item terpilih (klik ganda setara).
            if event.keyCode == 36, !sheetOpen, !inText, !vm.selectionMode,
               let id = vm.selectedId {
                NotificationCenter.default.post(name: .gettoShowInfo, object: id)
                return nil
            }
            let action = KeyHandler.resolve(
                keyCode: event.keyCode,
                modifiersEmpty: event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                characters: event.charactersIgnoringModifiers,
                inTextOrControl: inText,
                searchEmpty: vm.searchText.trimmingCharacters(in: .whitespaces).isEmpty,
                sheetOpen: sheetOpen,
                hasSelection: vm.selectionMode || vm.selectedId != nil,
                previewable: QuickLookService.shouldPreview(item: item, firstResponder: responder)
            )
            switch action {
            case .none:
                return event
            case .clearSelection:
                if vm.selectionMode {
                    vm.exitSelectionMode()
                } else {
                    vm.selectedId = nil
                }
                return nil
            case .quickLook:
                if let item = item,
                   QuickLookService.shared.toggle(urls: [URL(fileURLWithPath: item.destinationPath)]) { return nil }
                return event
            }
        }
    }

    @objc private func windowDidUpdate(_ note: Notification) {
        guard let window = note.object as? NSWindow,
              window.isVisible, window.canBecomeMain else { return }
        prepareWindowForInteraction(window)
    }

    /// Selesaikan inisialisasi malas jendela sebelum drag pertama, TANPA
    /// mengubah tampilan:
    /// - jadikan content view layer-backed lebih awal (AppKit mengonversi
    ///   seluruh hierarki saat perpindahan pertama bila belum),
    /// - paksa layout + render frame yang sudah ada,
    /// - bangun bayangan jendela sekarang (bukan saat mouseDown pertama).
    ///
    /// Drag jendela tetap ditangani AppKit secara native. Jangan memasang
    /// gesture kustom di area titlebar: itu memaksa event melewati SwiftUI
    /// sebelum jendela bergerak.
    private func prepareWindowForInteraction(_ window: NSWindow) {
        guard !didPrepareWindow else { return }
        didPrepareWindow = true
        NotificationCenter.default.removeObserver(
            self, name: NSWindow.didUpdateNotification, object: nil)
        window.isMovableByWindowBackground = false
        window.contentView?.wantsLayer = true
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        window.invalidateShadow()
        window.displayIfNeeded()
        Logger.log("window siap untuk interaksi")
    }

    @objc private func handleURLEvent(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let str = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: str) else { return }
        // Semua parsing/pendaftaran ada di URLRouter — jangan duplikat di sini.
        // (String URL sengaja tidak dicatat: query bisa memuat data sensitif.)
        Logger.log("AppleEvent URL diterima")
        URLRouter.handle(url)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let active = QueueManager.shared.items.filter {
            $0.status == .downloading || $0.status == .queued || $0.status == .seeding
        }
        guard !active.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("quit.title", value: "Hentikan unduhan yang berjalan?", comment: "")
        alert.informativeText = String(format: NSLocalizedString("quit.message", value: "%d unduhan masih aktif. Unduhan akan dijeda dan dapat dilanjutkan lain kali.", comment: ""), active.count)
        alert.addButton(withTitle: NSLocalizedString("quit.stop", value: "Hentikan & Keluar", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("common.cancel", value: "Batal", comment: ""))
        alert.alertStyle = .warning
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    /// Share Extension menulis tautan ke App Group; ambil saat aplikasi aktif.
    func applicationDidBecomeActive(_ notification: Notification) {
        let shared = SharedInbox.drain()
        guard !shared.isEmpty else { return }
        Logger.log("tautan dari Share Extension: \(shared.count)")
        QueueManager.shared.addLinks(shared.joined(separator: "\n"))
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        QueueManager.shared.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows where window.canBecomeMain { window.makeKeyAndOrderFront(nil) }
        }
        return true
    }
}
