import SwiftUI
import UniformTypeIdentifiers

struct AddDownloadSheet: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var queue: QueueManager
    @State private var linkText: String = ""
    @State private var showAdvanced = false
    @State private var customHeaders = ""
    @State private var cookies = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isVideoLink = false
    /// Paksa mode video/audio untuk situs yang belum ada di daftar host.
    /// Tanpa ini, link dari situs yt-dlp lain diunduh sebagai halaman HTML.
    @State private var forceMedia = false
    @State private var preview: MediaInfo?
    @State private var previewURL: String?
    @State private var previewError: String?
    @State private var loadingPreview = false
    @State private var previewTask: Task<Void, Never>?
    @State private var mediaOptions = MediaOptions()
    @State private var subtitleLangs = ""
    @State private var scheduleEnabled = false
    @State private var scheduledDate = Date().addingTimeInterval(3600)
    @State private var speedLimit: Int = 0
    @State private var checksumText = ""
    // Playlist
    @State private var showPlaylist = false
    @State private var playlistEntries: [MediaInfo] = []
    @State private var playlistSelected: Set<String> = []
    @State private var loadingPlaylist = false
    @State private var playlistError: String?
    /// URL playwright yang sedang dimuat — dipakai untuk membuang hasil usang.
    @State private var playlistURL: String?
    @State private var speedLimitError = false
    /// Teks awal dari sheet (dilewatkan GettoApp saat quick-paste / ⌘V).
    @State private var initialText: String
    /// Cegah submit ganda (Enter dua kali / klik cepat) sebelum sheet menutup.
    @State private var submitting = false

    init(queue: QueueManager, initialText: String = "") {
        self.queue = queue
        _initialText = State(initialValue: initialText)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
            Text(NSLocalizedString("add.title", value: "Tambah Unduhan", comment: ""))
                .font(gettoFont(16, weight: .bold, design: .rounded))

            // Kotak link FIXED agar tombol selalu terlihat (tidak melar)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.secondary.opacity(0.3), lineWidth: 1)
                    )
                TextEditor(text: $linkText)
                    .font(gettoFont(12.5))
                    .frame(height: 64)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .scrollContentBackground(.hidden)
                    .background(Color.clear)
                if linkText.isEmpty {
                    Text(NSLocalizedString("add.linkPlaceholder", value: "Tempel satu link per baris…", comment: ""))
                        .font(gettoFont(12.5))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 76)
            .accessibilityLabel(NSLocalizedString("add.linkLabel", value: "Kolom link", comment: ""))
            .onChange(of: linkText) { _ in detectVideo() }

            // Situs tak terdaftar: tawarkan mode media manual. Ini menutup
            // celah "link video diunduh sebagai HTML" untuk ribuan situs yt-dlp.
            if !isVideoLink, !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               ClipboardService.looksLikeMediaPage(firstLineOfInput) {
                Toggle(NSLocalizedString("add.forceMedia",
                       value: "Anggap sebagai video/audio (coba yt-dlp)", comment: ""),
                       isOn: $forceMedia)
                    .font(.callout)
                    .onChange(of: forceMedia) { _ in detectVideo() }
            }

            if loadingPreview {
                ProgressView(NSLocalizedString("add.loadingPreview", value: "Memuat pratinjau…", comment: ""))
                    .font(.callout)
            }
            if let err = previewError, !loadingPreview {
                Text(err).font(.caption).foregroundColor(.red).lineLimit(3)
            }
            if let p = preview {
                // View pratinjau terpusat (dulu duplikat mati).
                MediaPreviewSheet(info: p)
            }

            // Pilihan kualitas/format — tampil selama link adalah video,
            // walau pratinjau gagal (opsi tidak bergantung pada pratinjau).
            if isVideoLink || forceMedia {
                VStack(spacing: 8) {
                    optionRow(NSLocalizedString("add.quality", value: "Kualitas", comment: "")) {
                        Picker("", selection: $mediaOptions.quality) {
                            ForEach(MediaQuality.allCases, id: \.self) { q in Text(q.label).tag(q) }
                        }.labelsHidden()
                    }
                    optionRow(NSLocalizedString("add.format", value: "Format", comment: "")) {
                        Picker("", selection: $mediaOptions.container) {
                            ForEach(MediaVideoContainer.allCases, id: \.self) { c in Text(c.rawValue.uppercased()).tag(c) }
                        }.labelsHidden().disabled(mediaOptions.audioOnly)
                    }
                    if !mediaOptions.audioOnly {
                        optionRow(NSLocalizedString("add.codec", value: "Codec", comment: "")) {
                            Picker("", selection: $mediaOptions.videoCodec) {
                                ForEach(MediaVideoCodec.allCases, id: \.self) { v in Text(v.label).tag(v) }
                            }.labelsHidden()
                        }
                        .help(NSLocalizedString("add.codecHelp", value: "H.264 bisa diputar dan di-Quick Look di Mac Intel; Otomatis bisa menghasilkan AV1/VP9", comment: ""))
                    }
                    HStack {
                        Toggle(NSLocalizedString("add.audioOnly", value: "Audio saja", comment: ""), isOn: $mediaOptions.audioOnly)
                        Spacer()
                        if mediaOptions.audioOnly {
                            Picker("", selection: $mediaOptions.audioFormat) {
                                ForEach(MediaAudioFormat.allCases, id: \.self) { a in Text(a.rawValue.uppercased()).tag(a) }
                            }.labelsHidden()
                        }
                    }
                    .font(.callout)
                    HStack {
                        Text(NSLocalizedString("add.subtitle", value: "Subtitle", comment: ""))
                            .font(.callout)
                            .frame(width: 90, alignment: .leading)
                        TextField(NSLocalizedString("add.subtitleHint", value: "mis. id,en", comment: ""), text: $subtitleLangs)
                            .textFieldStyle(.roundedBorder)
                            .font(.callout)
                        Toggle(NSLocalizedString("add.embed", value: "Embed", comment: ""), isOn: $mediaOptions.embedSubtitle)
                            .font(.callout)
                    }
                    Button {
                        loadPlaylist()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "list.bullet.rectangle")
                            Text(NSLocalizedString("add.playlist.load", value: "Muat playlist / kanal", comment: ""))
                        }
                        .font(.callout)
                    }
                    .buttonStyle(.plain)
                    .noFocusRing()
                    .disabled(loadingPlaylist)
                    if let perr = playlistError {
                        Text(perr).font(.caption).foregroundColor(.red).lineLimit(2)
                    }
                }
            }

            DisclosureGroup(NSLocalizedString("add.advanced", value: "Lanjutan", comment: ""), isExpanded: $showAdvanced) {
                TextField(NSLocalizedString("add.headersHint", value: "Header kustom (Key: Value per baris)", comment: ""), text: $customHeaders)
                TextField(NSLocalizedString("add.cookies", value: "Cookie", comment: ""), text: $cookies)
                HStack {
                    TextField(NSLocalizedString("add.username", value: "Username", comment: ""), text: $username)
                    SecureField(NSLocalizedString("add.password", value: "Password", comment: ""), text: $password)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(NSLocalizedString("item.speedLimit", value: "Batas kecepatan (KB/s, 0 = global)", comment: ""))
                        TextField("0", value: clampedSpeedLimit, formatter: NumberFormatter())
                            .frame(width: 80)
                    }
                    if speedLimitError {
                        Text(NSLocalizedString("err.negativeValue", value: "Nilai tidak boleh negatif.", comment: ""))
                            .font(.caption2).foregroundColor(.red)
                    }
                }
                TextField(NSLocalizedString("add.checksumHint", value: "Checksum (md5:… atau sha256:…)", comment: ""), text: $checksumText)
                Toggle(NSLocalizedString("schedule.custom", value: "Jadwalkan…", comment: ""), isOn: $scheduleEnabled)
                if scheduleEnabled {
                    DatePicker(NSLocalizedString("schedule.title", value: "Waktu mulai", comment: ""),
                               selection: $scheduledDate, displayedComponents: [.date, .hourAndMinute])
                }
            }
            .font(.callout)

            HStack {
                Spacer()
Button(NSLocalizedString("common.cancel", value: "Batal", comment: "")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .noFocusRing()
                Button {
                    guard !submitting else { return }
                    submitting = true
                    // `add` adalah MainActor; Button meminta closure nonisolated.
                    let action = UncheckedBox(add)
                    Task { @MainActor in action.value() }
                } label: {
                    Text(NSLocalizedString("common.download", value: "Unduh", comment: ""))
                        .font(gettoFont(13.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 8)
                        .background(
                            (linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.gray : Color.blue).gradient,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .keyboardShortcut(.defaultAction)
                .disabled(submitting || linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel(NSLocalizedString("common.download", value: "Unduh", comment: ""))
            }
            }
            // Isi sheet memakai seluruh lebar ideal agar pratinjau tidak
            // sempit/terpotong saat sheet pertama dibuka.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(minWidth: 340, idealWidth: 420, minHeight: 400, idealHeight: 600)
        .onAppear {
            // Teks dari quick-paste / ⌘V / menu bar lebih utama daripada clipboard.
            if !initialText.isEmpty && linkText.isEmpty {
                linkText = initialText
                detectVideo()
            } else {
                // Autofill dari clipboard saat sheet dibuka
                let urls = ClipboardService.urlsInClipboard()
                if !urls.isEmpty && linkText.isEmpty {
                    linkText = urls.joined(separator: "\n")
                    detectVideo()
                }
            }
        }
        // Esc menutup sheet walau fokus ada di TextEditor/Picker.
        .onExitCommand { dismiss() }
        // Jangan biarkan pratinjau yt-dlp berjalan setelah sheet ditutup.
        .onDisappear { previewTask?.cancel() }
        .sheet(isPresented: $showPlaylist) {
            PlaylistPickerSheet(
                entries: playlistEntries,
                selected: $playlistSelected,
                onAdd: { addPlaylistEntries($0) }
            )
        }
    }

    /// Batas kecepatan tidak boleh negatif; clamp dan beri petunjuk inline.
    private var clampedSpeedLimit: Binding<Int> {
        Binding(get: { speedLimit }, set: { value in
            if value < 0 {
                speedLimitError = true
                speedLimit = 0
            } else {
                speedLimitError = false
                speedLimit = value
            }
        })
    }

    private func optionRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title)
                .font(.callout)
                .frame(width: 90, alignment: .leading)
            content()
            Spacer()
        }
    }

    /// Baris pertama input, dipakai untuk deteksi media dan pratinjau.
    private var firstLineOfInput: String {
        linkText.components(separatedBy: .newlines).first?
            .trimmingCharacters(in: .whitespaces) ?? ""
    }

    private func detectVideo() {
        // Batalkan request lama: tiap ketikan memicu detectVideo, tanpa cancel
        // request usang menumpuk, me-rate-limit YouTube, dan bisa menimpa hasil baru.
        previewTask?.cancel()
        let first = firstLineOfInput
        isVideoLink = ClipboardService.isVideoURL(first)
        // Mode paksa: perlakukan sebagai media walau host tidak terdaftar.
        let treatAsMedia = isVideoLink || forceMedia
        // Link baru: jangan biarkan judul/gambar pratinjau lama tampil
        // sementara yt-dlp memuat yang baru (bug pratinjau basi).
        if previewURL != first {
            preview = nil
            playlistURL = nil
            playlistError = nil
        }
        guard treatAsMedia, !first.isEmpty else {
            preview = nil; previewURL = nil; previewError = nil; loadingPreview = false
            return
        }
        previewURL = first
        loadingPreview = true
        previewError = nil
        previewTask = Task {
            // Debounce: tunggu pengguna selesai mengetik sebelum memanggil yt-dlp.
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            do {
                let proxy = queue.settings.proxyEnabled ? queue.settings.proxyAddress : nil
                let info = try await MediaEngine.shared.fetchPreview(
                    urlString: first,
                    headers: collectedHeaders(),
                    cookiesFromBrowser: queue.settings.cookiesFromBrowser,
                    proxy: proxy)
                await MainActor.run {
                    guard !Task.isCancelled, previewURL == first else { return } // hasil usang, abaikan
                    preview = info; loadingPreview = false
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled, previewURL == first else { return } // hasil usang, abaikan
                    loadingPreview = false; preview = nil
                    previewError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }

    /// Header dari bagian Lanjutan (dipakai pratinjau, playlist, dan unduhan).
    private func collectedHeaders() -> [String: String] {
        var headers: [String: String] = [:]
        for line in customHeaders.components(separatedBy: .newlines) {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty { headers[parts[0]] = parts[1] }
        }
        let cookieText = cookies.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cookieText.isEmpty {
            headers["Cookie"] = [headers["Cookie"], cookieText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "; ")
        }
        if !username.isEmpty {
            let cred = Data("\(username):\(password)".utf8).base64EncodedString()
            headers["Authorization"] = "Basic \(cred)"
        }
        return headers
    }

    private func loadPlaylist() {
        guard let first = linkText.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces),
              !first.isEmpty else { return }
        loadingPlaylist = true
        playlistError = nil
        previewTask?.cancel()
        let url = first
        playlistURL = url
        let headers = collectedHeaders()
        let browserCookies = queue.settings.cookiesFromBrowser
        previewTask = Task {
            do {
                let entries = try await MediaEngine.shared.fetchPlaylistEntries(
                    urlString: url, headers: headers, cookiesFromBrowser: browserCookies)
                await MainActor.run {
                    // Sheet bisa ditutup / link diubah saat fetch berjalan.
                    guard !Task.isCancelled, playlistURL == url else { return }
                    loadingPlaylist = false
                    if entries.isEmpty {
                        playlistError = NSLocalizedString("add.playlist.empty", value: "Playlist kosong atau tidak didukung.", comment: "")
                    } else {
                        playlistEntries = entries
                        playlistSelected = Set(entries.map { $0.id })
                        showPlaylist = true
                    }
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled, playlistURL == url else { return }
                    loadingPlaylist = false
                    playlistError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }

    private func addPlaylistEntries(_ entries: [MediaInfo]) {
        guard !entries.isEmpty else { return }
        let urls = entries.compactMap { $0.webpageURL }.joined(separator: "\n")
        let existingIDs = Set(queue.items.map { $0.id })
        let created = queue.addLinks(urls, headers: collectedHeaders())
        let fresh = created.filter { !existingIDs.contains($0.id) }
        if !checksumText.isEmpty { queue.setChecksum(fresh, raw: checksumText) }
        var opts = mediaOptions
        opts.subtitleLangs = subtitleLangs
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        queue.applyMediaOptions(ids: fresh.map { $0.id }, options: opts)
        if scheduleEnabled { queue.schedule(fresh, at: scheduledDate) }
        if speedLimit > 0 { queue.setSpeedLimit(fresh, kbps: speedLimit) }
        for info in entries {
            guard let match = fresh.first(where: {
                $0.urlString == info.webpageURL || $0.urlString == info.webpageURL?.replacingOccurrences(of: "https://", with: "http://")
            }) else { continue }
            let ext = opts.audioOnly ? opts.audioFormat.rawValue : opts.container.rawValue
            queue.applyMediaTitle(id: match.id, title: info.title, ext: ext,
                                  videoID: info.videoId, quality: opts.quality.rawValue)
        }
        playlistEntries = []
        dismiss()
    }

    private func add() {
        let headers = collectedHeaders()
        var perItemOptions = mediaOptions
        perItemOptions.subtitleLangs = subtitleLangs
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        // Bedakan item yang benar-benar baru dari duplikat yang sudah ada:
        // addLinks() mengembalikan item lama untuk URL aktif yang sama.
        let existingIDs = Set(queue.items.map { $0.id })
        let created = queue.addLinks(linkText, headers: headers)
        let fresh = created.filter { !existingIDs.contains($0.id) }
        if !checksumText.isEmpty { queue.setChecksum(fresh, raw: checksumText) }
        // Opsi ini hanya untuk unduhan kali ini — default global tidak diubah.
        if isVideoLink || forceMedia {
            queue.applyMediaOptions(ids: fresh.map { $0.id }, options: perItemOptions)
        }
        if scheduleEnabled {
            queue.schedule(fresh, at: scheduledDate)
        }
        if speedLimit > 0 {
            queue.setSpeedLimit(fresh, kbps: speedLimit)
        }
        // Ganti nama placeholder ("watch.mp4") dengan judul pratinjau HANYA
        // bila pratinjau masih cocok dengan baris pertama dan itemnya baru.
        let firstLine = linkText.components(separatedBy: .newlines).first?
            .trimmingCharacters(in: .whitespaces) ?? ""
        // Cocokkan lewat URL, bukan "item pertama": items diinsert di depan,
        // jadi menempel beberapa link sekaligus bisa memberi judul pratinjau ke
        // item yang salah (berkas tersimpan dengan nama video lain).
        if let info = preview, previewURL == firstLine,
           let match = fresh.first(where: { $0.status == .queued && $0.urlString == firstLine }) {
            let ext = perItemOptions.audioOnly ? perItemOptions.audioFormat.rawValue : perItemOptions.container.rawValue
            queue.applyMediaTitle(id: match.id, title: info.title, ext: ext,
                                  videoID: info.videoId, quality: perItemOptions.quality.rawValue)
        }
        dismiss()
    }
}

struct TorrentFilePickerSheet: View {
    @Environment(\.dismiss) var dismiss
    let files: [TorrentFileEntry]
    var title: String = ""
    @State private var selected: Set<Int>
    var onDone: ([Int]) -> Void
    var onCancel: () -> Void = {}

    init(files: [TorrentFileEntry], title: String = "",
         onDone: @escaping ([Int]) -> Void,
         onCancel: @escaping () -> Void = {}) {
        self.files = files
        self.title = title
        _selected = State(initialValue: Set(files.filter { $0.selected }.map { $0.index }))
        self.onDone = onDone
        self.onCancel = onCancel
    }

    var body: some View {
        VStack {
            Text(title.isEmpty
                 ? NSLocalizedString("torrent.pickTitle", value: "Pilih file dalam torrent", comment: "")
                 : title).font(.headline)
            Text(NSLocalizedString("torrent.pickHint", value: "Centang berkas yang ingin diunduh.", comment: ""))
                .font(.caption).foregroundColor(.secondary)
            List(files) { f in
                HStack {
                    Toggle("", isOn: Binding(
                        get: { selected.contains(f.index) },
                        set: { on in if on { selected.insert(f.index) } else { selected.remove(f.index) } }
                    )).labelsHidden()
                    Text((f.path as NSString).lastPathComponent).lineLimit(1)
                    Spacer()
                    Text(formatBytes(f.length)).font(.caption).foregroundColor(.secondary)
                }
            }
            .frame(minHeight: 200)
            HStack {
                Text(String(format: NSLocalizedString("torrent.pickCount", value: "%d dari %d berkas", comment: ""),
                            selected.count, files.count))
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                Button(NSLocalizedString("common.cancel", value: "Batal", comment: "")) {
                    onCancel(); dismiss()
                }
                .noFocusRing()
                Button(NSLocalizedString("common.download", value: "Unduh", comment: "")) {
                    onDone(Array(selected).sorted()); dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty)
                .noFocusRing()
            }
        }
        .padding()
        .frame(minWidth: 360, minHeight: 320)
        .onExitCommand { onCancel(); dismiss() }
    }
}

/// Daftar entri playlist/kanal dari yt-dlp (maks 200, lihat MediaEngine).
struct PlaylistPickerSheet: View {
    @Environment(\.dismiss) var dismiss
    let entries: [MediaInfo]
    @Binding var selected: Set<String>
    var onAdd: ([MediaInfo]) -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(String(format: NSLocalizedString("add.playlist.title", value: "Playlist — %d video", comment: ""), entries.count))
                    .font(.headline)
                Spacer()
                Button(NSLocalizedString("select.all", value: "Pilih Semua", comment: "")) {
                    if selected.count == entries.count { selected.removeAll() }
                    else { selected = Set(entries.map { $0.id }) }
                }
                .font(.caption).noFocusRing()
            }
            List(entries) { info in
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(
                        get: { selected.contains(info.id) },
                        set: { on in if on { selected.insert(info.id) } else { selected.remove(info.id) } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .accessibilityLabel(info.title)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.title).font(gettoFont(12.5, weight: .medium)).lineLimit(1)
                        HStack(spacing: 8) {
                            Text(info.channel ?? info.extractor ?? "").font(.caption).foregroundColor(.secondary)
                            Text(info.durationString).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
            }
            .frame(minHeight: 260)
            HStack {
                Text(String(format: NSLocalizedString("select.count", value: "%d dipilih", comment: ""), selected.count))
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                Button(NSLocalizedString("common.cancel", value: "Batal", comment: "")) { dismiss() }
                    .noFocusRing()
                Button(NSLocalizedString("common.download", value: "Unduh", comment: "")) {
                    onAdd(entries.filter { selected.contains($0.id) })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty)
                .noFocusRing()
            }
        }
        .padding()
        .frame(minWidth: 360, minHeight: 360)
        .onExitCommand { dismiss() }
    }
}
