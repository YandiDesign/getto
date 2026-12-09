import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Daftarkan handler AppleEvent untuk scheme getto: & magnet: (cadangan selain SwiftUI onOpenURL)
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURLEvent(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        // Hangatkan jalur pindah jendela. macOS menyiapkan layer/bayangan
        // window saat perpindahan pertama; tanpa ini drag jendela pertama
        // terasa berat walau tidak ada kerja di kode kita. Ulangi dua kali
        // (awal + setelah UI siap) agar lapisan benar-benar hangat.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            AppDelegate.prewarmWindowMove()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            AppDelegate.prewarmWindowMove()
        }
        // Space → Quick Look; Escape → tutup detail (via KeyHandler).
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let vm = DownloadListViewModel.shared
            let item = QueueManager.shared.items.first(where: { $0.id == vm.selectedId })
            let responder = NSApp.keyWindow?.firstResponder
            let inText = (responder is NSTextView) || (responder is NSControl)
            let keyWindow = NSApp.keyWindow
            // Saat sheet tampil, keyWindow adalah jendela sheet itu sendiri,
            // jadi harus dicek sheetParent-nya juga (hanya attachedSheet tidak
            // cukup — kalau tidak, Esc dianggap untuk list dan isinya hilang).
            let sheetOpen = (keyWindow?.attachedSheet != nil) || (keyWindow?.sheetParent != nil)
            let cmd = event.modifierFlags.contains(.command)
            // ⌘A saat mode pilih → pilih semua yang terlihat di daftar.
            // Jangan rebut ⌘A bila fokus ada di kolom teks (field harus bisa
            // Select All seperti biasa). `charactersIgnoringModifiers` dipakai
            // supaya tidak bergantung pada ANSI keyCode keyboard layout.
            let selectAllKey = event.charactersIgnoringModifiers?.lowercased() == "a"
            if vm.selectionMode, cmd, selectAllKey, !event.modifierFlags.contains(.option),
               !inText, !sheetOpen {
                let list = vm.filtered(QueueManager.shared.items)
                vm.setAllChecked(!vm.allChecked(in: list), in: list)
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

    /// Geser jendela lalu kembalikan, plus paksa render/shadow. Cukup untuk
    /// memicu perhitungan layer/bayangan window sebelum drag pertama.
    private static func prewarmWindowMove() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
              !window.isMiniaturized else { return }
        let origin = window.frame.origin
        // Geser lebih besar agar macOS benar-benar menghitung ulang layer.
        window.setFrameOrigin(NSPoint(x: origin.x + 4, y: origin.y + 4))
        window.displayIfNeeded()
        window.invalidateShadow()
        window.setFrameOrigin(origin)
        window.displayIfNeeded()
        Logger.log("prewarm window move")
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
