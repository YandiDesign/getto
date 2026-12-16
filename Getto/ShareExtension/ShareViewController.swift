import AppKit
import Foundation
import UniformTypeIdentifiers

/// Share Extension macOS: terima URL/teks dari menu Share, simpan ke App Group,
/// lalu aplikasi mengambilnya saat aktif. Tidak membuka URL scheme dari dalam
/// extension karena API AppKit tersebut tidak tersedia untuk app extension.
final class ShareViewController: NSViewController {
    private var urls: [String] = []
    private var infoField: NSTextField?
    private var sendButton: NSButton?

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 170))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let title = NSTextField(labelWithString: "Kirim ke Getto")
        title.font = .boldSystemFont(ofSize: 15)

        let info = NSTextField(labelWithString: "Menyiapkan tautan…")
        info.textColor = .secondaryLabelColor
        info.lineBreakMode = .byTruncatingMiddle
        info.maximumNumberOfLines = 3
        infoField = info

        let cancel = NSButton(title: "Batal", target: self, action: #selector(cancel))
        cancel.focusRingType = .none
        cancel.keyEquivalent = "\u{1b}"
        let send = NSButton(title: "Kirim", target: self, action: #selector(send))
        send.focusRingType = .none
        send.keyEquivalent = "\r"
        send.isEnabled = false
        sendButton = send

        let buttons = NSStackView(views: [cancel, send])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.alignment = .centerY

        let stack = NSStackView(views: [title, info, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -20)
        ])
        extractItems()
    }

    private func extractItems() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return }
        let providers = items.flatMap { $0.attachments ?? [] }
        // Tanpa lampiran, jangan biarkan UI tertahan di "Menyiapkan tautan…":
        // refreshInfo menampilkan pesan kosong dan mematikan tombol Kirim.
        guard !providers.isEmpty else { refreshInfo(); return }
        // DispatchGroup aman dipakai lintas thread tetapi bukan Sendable;
        // bungkus agar bisa ditangkap closure @Sendable milik NSItemProvider.
        let group = SendableGroup()
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                group.group.enter()
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { data, _ in
                    defer { group.group.leave() }
                    let value: String?
                    if let url = data as? URL { value = url.absoluteString }
                    else if let text = data as? String { value = text }
                    else { value = nil }
                    if let value {
                        DispatchQueue.main.async { self.append(value) }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                group.group.enter()
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { data, _ in
                    defer { group.group.leave() }
                    if let text = data as? String {
                        DispatchQueue.main.async { self.append(text) }
                    } else if let data = data as? Data,
                              let text = String(data: data, encoding: .utf8) {
                        DispatchQueue.main.async { self.append(text) }
                    }
                }
            }
        }
        group.group.notify(queue: .main) { [weak self] in self?.refreshInfo() }
    }

    private func append(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, urls.count < 20, !urls.contains(text) else { return }
        urls.append(text)
        refreshInfo()
    }

    private func refreshInfo() {
        if urls.isEmpty {
            infoField?.stringValue = "Tidak ada tautan yang bisa dikirim."
            sendButton?.isEnabled = false
        } else {
            infoField?.stringValue = urls.joined(separator: "\n")
            sendButton?.isEnabled = true
        }
    }

    @objc private func send() {
        guard !urls.isEmpty else {
            cancel()
            return
        }
        SharedInbox.enqueue(urls)
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }

    @objc private func cancel() {
        extensionContext?.cancelRequest(
            withError: NSError(domain: "com.getto.app.share", code: 1,
                               userInfo: [NSLocalizedDescriptionKey: "Dibatalkan"]))
    }
}

/// Pembungkus Sendable untuk DispatchGroup (operasinya sendiri thread-safe).
private final class SendableGroup: @unchecked Sendable {
    let group = DispatchGroup()
}
