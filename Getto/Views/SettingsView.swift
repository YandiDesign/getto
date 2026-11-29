import SwiftUI

private func tr(_ key: String, _ fallback: String) -> String {
    NSLocalizedString(key, value: fallback, comment: "")
}

/// Jendela Pengaturan bergaya tab toolbar (macOS 13: TabView).
struct SettingsView: View {
    @ObservedObject var vm: SettingsViewModel
    /// Mulai dari ID yang benar-benar tersimpan, bukan placeholder — kalau
    /// tidak, sekali klik "Pasang integrasi" bisa menimpa allowed_origins yang
    /// sudah bekerja dengan ID contoh.
    @State private var extensionID: String = NativeHostInstaller.savedExtensionID
    @AppStorage("getto.appearance") private var appearance: String = "system"
    @AppStorage("getto.language") private var language: String = "system"
    @AppStorage("getto.uiScale") private var uiScale: Double = 1.0
    @State private var showRestartHint = false
    @State private var showResetConfirm = false
    @State private var showInlineLog = false
    @State private var portInputError = false

    var body: some View {
        TabView {
            generalTab.tabItem { Label(tr("settings.tab.general", "Umum"), systemImage: "gear") }.tag(0)
            downloadsTab.tabItem { Label(tr("settings.tab.downloads", "Unduhan"), systemImage: "arrow.down.circle") }.tag(1)
            videoTab.tabItem { Label(tr("settings.tab.video", "Video"), systemImage: "play.rectangle") }.tag(2)
            torrentTab.tabItem { Label(tr("settings.tab.torrent", "Torrent"), systemImage: "arrow.2.circlepath") }.tag(3)
            networkTab.tabItem { Label(tr("settings.tab.network", "Jaringan"), systemImage: "network") }.tag(4)
            browserTab.tabItem { Label(tr("settings.tab.browser", "Browser"), systemImage: "globe") }.tag(5)
            advancedTab.tabItem { Label(tr("settings.tab.advanced", "Lanjutan"), systemImage: "wrench") }.tag(6)
        }
        // queue.settings bisa berubah dari DetailPanel/QueueManager; jaga agar
        // salinan value di VM tetap sinkron (VM menyaring write-back -> no loop).
        .onReceive(QueueManager.shared.$settings) { newSettings in
            vm.syncFromQueue(newSettings)
        }
        .frame(minWidth: 540, minHeight: 420)
        .padding()
    }

    private var generalTab: some View {
        Form {
            LabeledContent(tr("settings.downloadDir", "Folder unduhan")) {
                HStack {
                    Text(vm.settings.downloadDirectory).font(.caption).lineLimit(1).truncationMode(.middle)
                    Button(tr("settings.choose", "Pilih…")) { chooseDownloadDir() }
                        .noFocusRing()
                }
            }
            Toggle(tr("settings.launchAtLogin", "Jalankan Getto saat login"), isOn: $vm.settings.launchAtLogin)
            Toggle(tr("settings.firstRunNotice", "Tampilkan catatan tanggung jawab saat pertama dibuka"), isOn: $vm.settings.showFirstRunNotice)
            Picker(tr("settings.appearance", "Tampilan"), selection: $appearance) {
                Text(tr("settings.appearance.system", "Mengikuti sistem")).tag("system")
                Text(tr("settings.appearance.light", "Terang")).tag("light")
                Text(tr("settings.appearance.dark", "Gelap")).tag("dark")
            }
            Group {
                Stepper("Skala antarmuka", value: $uiScale, in: 0.75...2.0, step: 0.05)
                    .onChange(of: uiScale) { vm.settings.uiScale = $0 }
                Text(tr("settings.uiScaleNote", "Ukuran teks & kontrol mengikuti skala; glyph tetap tajam."))
                    .font(.caption).foregroundColor(.secondary)
            }
            Picker(tr("settings.language", "Bahasa"), selection: $language) {
                Text(tr("settings.language.system", "Mengikuti sistem")).tag("system")
                Text("Indonesia").tag("id")
                Text("English").tag("en")
            }
            .onChange(of: language) { _ in
                vm.applyLanguage(language)
                showRestartHint = true
            }
            if showRestartHint {
                HStack {
                    Text(tr("settings.language.restart", "Bahasa diterapkan setelah aplikasi dimulai ulang."))
                        .font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button(tr("settings.language.quitApply", "Keluar & Terapkan")) {
                        NSApp.terminate(nil)
                    }
                    .noFocusRing()
                }
            }
            Group {
                Toggle(tr("settings.notifyDone", "Notifikasi saat unduhan selesai"), isOn: $vm.settings.notifyCompleted)
                Toggle(tr("settings.notifyFail", "Notifikasi saat unduhan gagal"), isOn: $vm.settings.notifyFailed)
                Toggle(tr("settings.autoOpen", "Buka file otomatis setelah selesai"), isOn: $vm.settings.autoOpenCompleted)
                Toggle(tr("settings.autoUnarchive", "Ekstrak arsip otomatis (zip/tar)"), isOn: $vm.settings.autoUnarchiveCompleted)
                Toggle(tr("settings.organize", "Rapikan ke folder per kategori"), isOn: $vm.settings.organizeByCategory)
                Toggle(tr("settings.shutdown", "Matikan komputer saat semua unduhan selesai"), isOn: $vm.settings.shutdownWhenDone)
            }
            Text(tr("settings.shutdownNote", "Komputer dimatikan 60 detik setelah selesai (bisa dibatalkan dengan menambah unduhan). Butuh izin Aksesibilitas saat pertama dipakai."))
                .font(.caption).foregroundColor(.secondary)
            Text(tr("settings.privacy", "Getto tidak mengirim data apa pun ke server pihak ketiga."))
                .font(.caption).foregroundColor(.secondary)
        }
    }

    private var downloadsTab: some View {
        Form {
            Stepper(String(format: tr("settings.concurrent", "Unduhan bersamaan: %d"), vm.settings.maxConcurrentDownloads), value: $vm.settings.maxConcurrentDownloads, in: 1...10)
            Stepper(String(format: tr("settings.segments", "Segmen per file: %d"), vm.settings.segmentsPerDownload), value: $vm.settings.segmentsPerDownload, in: 1...16)
            Stepper(String(format: tr("settings.retry", "Retry unduhan gagal: %d kali"), vm.settings.maxRetryAttempts), value: $vm.settings.maxRetryAttempts, in: 0...5)
            Stepper(String(format: tr("settings.engineRetry", "Retry mesin gagal: %d kali"), vm.settings.maxEngineRetryAttempts), value: $vm.settings.maxEngineRetryAttempts, in: 0...5)
            HStack {
                Text(tr("settings.speedLimit", "Batas kecepatan global (KB/s, 0 = tanpa batas)"))
                TextField("0", value: nonNegativeInt($vm.settings.globalSpeedLimitKBps), formatter: NumberFormatter())
                    .frame(width: 80)
            }
            Toggle(tr("settings.scheduleBandwidth", "Jadwalkan batas kecepatan per jam"), isOn: $vm.settings.bandwidthScheduleEnabled)
            if vm.settings.bandwidthScheduleEnabled {
                Group {
                    HStack {
                        Text(tr("settings.window", "Jendela (jam 0–23)"))
                        TextField("0", value: clampedInt($vm.settings.bandwidthStartHour, 0...23), formatter: NumberFormatter()).frame(width: 46)
                        Text("→")
                        TextField("0", value: clampedInt($vm.settings.bandwidthEndHour, 0...23), formatter: NumberFormatter()).frame(width: 46)
                        Spacer()
                        Text(tr("settings.limit", "Batas KB/s"))
                        TextField("0", value: nonNegativeInt($vm.settings.scheduledSpeedLimitKBps), formatter: NumberFormatter()).frame(width: 70)
                    }
                    Text(tr("settings.windowNote", "Contoh 23 → 7 berarti malam sampai pagi. Mode lambat selalu mengalahkan jadwal."))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Picker(tr("settings.ifExists", "Jika file sudah ada"), selection: $vm.settings.duplicateBehavior) {
                Text(tr("settings.exists.rename", "Ganti nama")).tag("rename")
                Text(tr("settings.exists.overwrite", "Timpa")).tag("overwrite")
                Text(tr("settings.exists.skip", "Lewati")).tag("skip")
            }
        }
    }

    private var videoTab: some View {
        Form { videoTabContent }
            .onAppear { vm.checkYtDlpVersion() }
    }

    private var videoTabContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(tr("settings.defQuality", "Kualitas default"), selection: $vm.settings.defaultQuality) {
                ForEach(MediaQuality.allCases, id: \.self) { q in Text(q.label).tag(q) }
            }
            Picker(tr("settings.defContainer", "Format default"), selection: $vm.settings.defaultContainer) {
                ForEach(MediaVideoContainer.allCases, id: \.self) { c in Text(c.rawValue.uppercased()).tag(c) }
            }
            Picker(tr("settings.defCodec", "Codec video default"), selection: $vm.settings.defaultVideoCodec) {
                ForEach(MediaVideoCodec.allCases, id: \.self) { v in Text(v.label).tag(v) }
            }
            Picker(tr("settings.audioFormat", "Format audio"), selection: $vm.settings.defaultAudioFormat) {
                ForEach(MediaAudioFormat.allCases, id: \.self) { a in Text(a.rawValue.uppercased()).tag(a) }
            }
            Toggle(tr("settings.audioOnlyDefault", "Audio saja sebagai default"), isOn: $vm.settings.defaultAudioOnly)
            Toggle(tr("settings.includeVideoID", "Tambahkan ID video di nama file"), isOn: $vm.settings.includeVideoIDInFilename)
                .help(tr("settings.includeVideoID.note", "Contoh: Judul Video [dQw4w9WgXcQ].mp4. Matikan agar nama file hanya judul."))

            Picker(tr("settings.cookiesFromBrowser", "Cookie browser otomatis (video)"), selection: $vm.settings.cookiesFromBrowser) {
                Text(tr("settings.cookiesFromBrowser.off", "Mati")).tag("")
                Text("Chrome").tag("chrome")
                Text("Chromium").tag("chromium")
                Text("Brave").tag("brave")
                Text("Edge").tag("edge")
                Text("Firefox").tag("firefox")
                Text("Safari").tag("safari")
            }
            Text(tr("settings.cookiesFromBrowser.note", "Untuk link yang ditempel manual (tanpa lewat ekstensi). Butuh akses keychain sekali."))
                .font(.caption).foregroundColor(.secondary)
            HStack {
                Text(tr("settings.defaultSubtitle", "Bahasa subtitle default"))
                    .frame(width: 170, alignment: .leading)
                TextField(tr("add.subtitleHint", "mis. id,en"), text: Binding(
                    get: { vm.settings.defaultSubtitleLangs.joined(separator: ",") },
                    set: { value in
                        vm.settings.defaultSubtitleLangs = value
                            .components(separatedBy: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                            .filter { !$0.isEmpty }
                    }
                ))
                .textFieldStyle(.roundedBorder)
                Toggle(tr("add.embed", "Embed"), isOn: $vm.settings.defaultEmbedSubtitle)
            }
            engineUpdateRow
        }
    }

    private var engineUpdateRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Button(tr("settings.updateEngine", "Perbarui mesin yt-dlp")) { vm.updateYtDlp() }
                    .noFocusRing()
                    .disabled(vm.isUpdatingEngine)
                if vm.isUpdatingEngine {
                    ProgressView()
                        .accessibilityLabel(tr("settings.updateEngine.running", "Memperbarui yt-dlp…"))
                }
                Text(vm.ytDlpVersion)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let engineError = vm.engineError {
                Text(engineError)
                    .font(.caption)
                    .foregroundColor(.red)
                    .lineLimit(2)
            }
        }
    }

    private var torrentTab: some View {
        Form {
            HStack {
                Text(tr("settings.inPort", "Port masuk"))
                TextField("port", value: torrentPortBinding, formatter: NumberFormatter()).frame(width: 80)
            }
            if portInputError {
                Text(tr("err.badTorrentPort", "Port torrent tidak valid (harus 1–65535)."))
                    .font(.caption2).foregroundColor(.red)
            }
            HStack {
                Text(tr("settings.dlLimit", "Batas unduh (KB/s, 0 = tanpa batas)"))
                TextField("0", value: nonNegativeInt($vm.settings.torrentDownloadLimitKBps), formatter: NumberFormatter()).frame(width: 80)
            }
            HStack {
                Text(tr("settings.ulLimit", "Batas unggah (KB/s, 0 = tanpa batas)"))
                TextField("0", value: nonNegativeInt($vm.settings.torrentUploadLimitKBps), formatter: NumberFormatter()).frame(width: 80)
            }
            Toggle(tr("DHT", "DHT"), isOn: $vm.settings.torrentDHT)
            Toggle(tr("settings.pex", "Peer Exchange (PEX)"), isOn: $vm.settings.torrentPEX)
            Toggle(tr("settings.encryption", "Enkripsi"), isOn: $vm.settings.torrentEncryption)
            HStack {
                Text(tr("settings.seedRatio", "Batas rasio seeding"))
                TextField("1.0", value: nonNegativeDouble($vm.settings.torrentSeedRatioLimit), formatter: NumberFormatter()).frame(width: 80)
            }
            Toggle(tr("settings.handleMagnet", "Tangani magnet link"), isOn: $vm.settings.handleMagnetLinksEnabled)
            Toggle(tr("settings.handleTorrent", "Tangani file .torrent"), isOn: $vm.settings.handleTorrentFilesEnabled)
        }
    }

    private var networkTab: some View {
        Form {
            TextField(tr("settings.cookies", "Cookie"), text: $vm.settings.cookies)
            HStack {
                TextField(tr("settings.username", "Username (basic auth)"), text: $vm.settings.httpUsername)
                SecureField(tr("settings.password", "Password"), text: $vm.settings.httpPassword)
            }
            Text(tr("settings.headersNote", "Header kustom per unduhan diisi lewat sheet Tambah → Lanjutan."))
                .font(.caption).foregroundColor(.secondary)
            Divider()
            Toggle(tr("settings.proxyEnable", "Gunakan proxy (HTTP/SOCKS)"), isOn: $vm.settings.proxyEnabled)
            TextField(tr("settings.proxyAddress", "Alamat proxy, cth. socks5://127.0.0.1:1080"), text: $vm.settings.proxyAddress)
                .font(.caption).textSelection(.enabled)
                .disabled(!vm.settings.proxyEnabled)
            Text(tr("settings.proxyNote", "Berlaku untuk unduhan baru. Kosongkan alamat untuk memakai proxy sistem."))
                .font(.caption).foregroundColor(.secondary)
        }
    }

    private var browserTab: some View {
        Form {
            LabeledContent(tr("settings.extStatus", "Status ekstensi"), value: vm.nativeHostStatus)
            LabeledContent(tr("browser.firefox", "Firefox"),
                           value: vm.firefoxInstalled
                               ? tr("browser.installed", "Terpasang")
                               : tr("browser.notInstalled", "Belum dipasang"))
            TextField(tr("settings.extID", "ID Ekstensi Chrome"), text: $extensionID).font(.caption).textSelection(.enabled)
            HStack {
                Button(tr("settings.install", "Pasang integrasi")) {
                    vm.installNativeHost(extensionID: extensionID)
                }
                .noFocusRing()
                .disabled(!QueueManager.isValidExtensionID(extensionID))
                if let folder = extensionFolderURL {
                    Button(tr("settings.openFolder", "Buka folder ekstensi")) {
                        NSWorkspace.shared.open(folder)
                    }
                    .noFocusRing()
                } else {
                    Button(tr("settings.openFolder", "Buka folder ekstensi")) { }
                        .disabled(true)
                        .help(tr("settings.openFolder.missing", "Folder chrome-extension tidak dibundel dalam aplikasi ini."))
                }
            }
            if !vm.installResult.isEmpty {
                Text(String(format: tr("settings.installedBrowsers", "Terpasang untuk: %@"),
                            vm.installResult.joined(separator: ", ")))
                    .font(.caption).foregroundColor(.green)
            }
            if let err = vm.installError {
                Text(err).font(.caption).foregroundColor(.red)
            }
            if extensionFolderURL == nil {
                Text(tr("settings.openFolder.missing", "Folder chrome-extension tidak dibundel dalam aplikasi ini."))
                    .font(.caption).foregroundColor(.secondary)
            }
            Text(tr("settings.browserHelp", "Pasang ekstensi: chrome://extensions → Developer mode → Load unpacked → pilih folder chrome-extension. Masukkan ID ekstensi ke kolom di atas, lalu klik Pasang integrasi."))
                .font(.caption).foregroundColor(.secondary)
        }
        .onAppear {
            vm.refreshNativeHostStatus()
            extensionID = NativeHostInstaller.savedExtensionID
        }
    }

    private var advancedTab: some View {
        Form {
            Button(tr("settings.showLog", "Tampilkan Log")) { Logger.revealLog() }
                .noFocusRing()
            Button(showInlineLog
                   ? tr("settings.hideInlineLog", "Sembunyikan Log")
                   : tr("settings.showInlineLog", "Lihat Log di Aplikasi")) {
                showInlineLog.toggle()
            }
            .noFocusRing()
            if showInlineLog {
                ScrollView {
                    Text(verbatim: Logger.recentLines().isEmpty
                         ? tr("settings.logEmpty", "Belum ada log.")
                         : Logger.recentLines())
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 180)
                .padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }
            TextField(tr("settings.template", "Template nama file (opsional)"), text: $vm.settings.filenameTemplate)
            Text(tr("settings.templateNote", "Placeholder: {filename}, {title}, {site}, {date}, {quality}, {id}."))
                .font(.caption).foregroundColor(.secondary)
            Button(tr("settings.clearHistory", "Hapus riwayat unduhan")) {
                QueueManager.shared.clearHistory()
            }
            .noFocusRing()
            Button(tr("settings.resetQueue", "Reset antrean (hapus semua)")) {
                showResetConfirm = true
            }
            .noFocusRing()
            .confirmationDialog(tr("settings.resetQueue", "Reset antrean (hapus semua)"), isPresented: $showResetConfirm) {
                Button(tr("settings.resetQueue.files", "Hapus semua + file"), role: .destructive) {
                    QueueManager.shared.resetAll(deleteFiles: true)
                }
                Button(tr("settings.resetQueue.listOnly", "Hapus dari daftar saja")) {
                    QueueManager.shared.resetAll(deleteFiles: false)
                }
                Button(tr("common.cancel", "Batal"), role: .cancel) {}
            } message: {
                Text(tr("settings.resetQueue.confirm", "Hapus seluruh antrean? Tindakan ini tidak bisa dibatalkan."))
            }
            Text(tr("settings.sandboxNote", "Sandbox: nonaktif. Hardened Runtime: aktif. Binary pendukung ditandatangani di dalam bundle."))
                .font(.caption).foregroundColor(.secondary)
        }
    }

    // MARK: - Validasi angka

    private func clampedInt(_ value: Binding<Int>, _ range: ClosedRange<Int>) -> Binding<Int> {
        Binding(get: { value.wrappedValue },
                set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) })
    }

    private func nonNegativeInt(_ value: Binding<Int>) -> Binding<Int> {
        clampedInt(value, 0...Int.max)
    }

    private func nonNegativeDouble(_ value: Binding<Double>) -> Binding<Double> {
        Binding(get: { value.wrappedValue }, set: { value.wrappedValue = max(0, $0) })
    }

    /// Port: clamp ke 1…65535, dan tampilkan `err.badTorrentPort` bila user
    /// mengetik nilai di luar rentang.
    private var torrentPortBinding: Binding<Int> {
        Binding(get: { vm.settings.torrentPort }, set: { newValue in
            if newValue < 1 || newValue > 65535 {
                portInputError = true
            } else {
                portInputError = false
                vm.settings.torrentPort = newValue
            }
        })
    }

    // MARK: - Folder ekstensi

    /// Cari folder `chrome-extension` yang memang dibundel. Folder ini tidak
    /// selalu ikut ke dalam .app, jadi jangan mengganti dengan induk /Applications.
    private var extensionFolderURL: URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let bundled = Bundle.main.url(forResource: "chrome-extension", withExtension: nil) {
            candidates.append(bundled)
        }
        if let resource = Bundle.main.resourceURL {
            candidates.append(resource.appendingPathComponent("chrome-extension", isDirectory: true))
        }
        candidates.append(Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("chrome-extension", isDirectory: true))
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    private func chooseDownloadDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url {
            vm.settings.downloadDirectory = url.path
        }
    }
}
