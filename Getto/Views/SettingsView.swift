import SwiftUI

private func tr(_ key: String, _ fallback: String) -> String {
    NSLocalizedString(key, value: fallback, comment: "")
}

/// Jendela Pengaturan: tab di toolbar, tiap tab berisi kartu bertingkat.
/// Semua binding tetap memakai `SettingsViewModel`/`AppSettings` yang sama —
/// perubahan hanya pada presentasi.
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
    /// Tab aktif untuk navigasi ringkas (aplikasi satu jendela kecil).
    @State private var tab: Int = 0

    private let tabItems: [(id: Int, title: String, icon: String)] = [
        (0, tr("settings.tab.general", "Umum"), "gearshape"),
        (1, tr("settings.tab.downloads", "Unduhan"), "arrow.down.circle"),
        (2, tr("settings.tab.video", "Video"), "play.rectangle"),
        (3, tr("settings.tab.torrent", "Torrent"), "arrow.left.arrow.right.circle"),
        (4, tr("settings.tab.network", "Jaringan"), "network"),
        (5, tr("settings.tab.browser", "Browser"), "puzzlepiece.extension"),
        (6, tr("settings.tab.advanced", "Lanjutan"), "wrench.and.screwdriver"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            // TabView macOS tidak muat di jendela 440 pt; chip yang bisa
            // digulir horizontal mempertahankan semua tab yang sama.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(tabItems, id: \.id) { item in
                        Button { tab = item.id } label: {
                            Label(item.title, systemImage: item.icon)
                                .font(.caption.weight(tab == item.id ? .semibold : .regular))
                                .foregroundColor(tab == item.id ? .accentColor : .primary)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(Capsule().fill(
                                    tab == item.id
                                        ? Color.accentColor.opacity(0.16)
                                        : Color.primary.opacity(0.05)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .noFocusRing()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            Divider()
            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // queue.settings bisa berubah dari DetailPanel/QueueManager; jaga agar
        // salinan value di VM tetap sinkron (VM menyaring write-back -> no loop).
        .onReceive(QueueManager.shared.$settings) { newSettings in
            vm.syncFromQueue(newSettings)
        }
        .frame(minWidth: 360, minHeight: 460)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case 1: downloadsTab
        case 2: videoTab
        case 3: torrentTab
        case 4: networkTab
        case 5: browserTab
        case 6: advancedTab
        default: generalTab
        }
    }

    // MARK: - Kerangka halaman

    private func page<Content: View>(_ title: String, _ subtitle: String,
                                     icon: String, tint: Color = .accentColor,
                                     @ViewBuilder content: () -> Content) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 38, height: 38)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.title3.weight(.semibold))
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 2)
                content()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Baris label + kontrol yang sejajar kanan.
    private func row<Control: View>(_ label: String,
                                    @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            control()
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func numberField(_ value: Binding<Int>, width: CGFloat = 72) -> some View {
        TextField("0", value: value, formatter: NumberFormatter())
            .multilineTextAlignment(.trailing)
            .textFieldStyle(.roundedBorder)
            .frame(width: width)
    }

    private func stepper(_ label: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(value.wrappedValue)")
                .font(.body.monospacedDigit())
                .foregroundStyle(.secondary)
            Stepper("", value: value, in: range)
                .labelsHidden()
        }
    }

    // MARK: - Umum

    private var generalTab: some View {
        page(tr("settings.tab.general", "Umum"),
             tr("settings.page.general", "Folder simpan, tampilan, dan notifikasi"),
             icon: "gearshape") {
            SettingsCard(tr("settings.section.location", "Lokasi & aplikasi"), icon: "folder") {
                row(tr("settings.downloadDir", "Folder unduhan")) {
                    HStack(spacing: 8) {
                        Text(vm.settings.downloadDirectory)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: 260, alignment: .trailing)
                        Button(tr("settings.choose", "Pilih…")) { chooseDownloadDir() }
                            .noFocusRing()
                    }
                }
                Toggle(tr("settings.launchAtLogin", "Jalankan Getto saat login"),
                       isOn: $vm.settings.launchAtLogin)
                Toggle(tr("settings.firstRunNotice", "Tampilkan catatan tanggung jawab saat pertama dibuka"),
                       isOn: $vm.settings.showFirstRunNotice)
            }

            SettingsCard(tr("settings.section.appearance", "Tampilan"), icon: "paintbrush") {
                row(tr("settings.appearance", "Tema")) {
                    Picker("", selection: $appearance) {
                        Text(tr("settings.appearance.system", "Mengikuti sistem")).tag("system")
                        Text(tr("settings.appearance.light", "Terang")).tag("light")
                        Text(tr("settings.appearance.dark", "Gelap")).tag("dark")
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(tr("settings.uiScale", "Skala antarmuka"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(String(format: "%.0f%%", uiScale * 100))
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Stepper("", value: $uiScale, in: 0.75...2.0, step: 0.05)
                        .labelsHidden()
                        .onChange(of: uiScale) { vm.settings.uiScale = $0 }
                }
                note(tr("settings.uiScaleNote", "Ukuran teks & kontrol mengikuti skala; glyph tetap tajam."))
                Divider().opacity(0.5)
                row(tr("settings.language", "Bahasa")) {
                    Picker("", selection: $language) {
                        Text(tr("settings.language.system", "Mengikuti sistem")).tag("system")
                        Text("Indonesia").tag("id")
                        Text("English").tag("en")
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    .onChange(of: language) { _ in
                        vm.applyLanguage(language)
                        showRestartHint = true
                    }
                }
                if showRestartHint {
                    HStack(spacing: 8) {
                        Text(tr("settings.language.restart", "Bahasa diterapkan setelah aplikasi dimulai ulang."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button(tr("settings.language.quitApply", "Keluar & Terapkan")) {
                            NSApp.terminate(nil)
                        }
                        .noFocusRing()
                        .controlSize(.small)
                    }
                }
            }

            SettingsCard(tr("settings.section.notifications", "Notifikasi & tindakan"), icon: "bell") {
                Toggle(tr("settings.notifyDone", "Notifikasi saat unduhan selesai"),
                       isOn: $vm.settings.notifyCompleted)
                Toggle(tr("settings.notifyFail", "Notifikasi saat unduhan gagal"),
                       isOn: $vm.settings.notifyFailed)
                Toggle(tr("settings.autoOpen", "Buka file otomatis setelah selesai"),
                       isOn: $vm.settings.autoOpenCompleted)
                Toggle(tr("settings.autoUnarchive", "Ekstrak arsip otomatis (zip/tar)"),
                       isOn: $vm.settings.autoUnarchiveCompleted)
                Toggle(tr("settings.organize", "Rapikan ke folder per kategori"),
                       isOn: $vm.settings.organizeByCategory)
                Toggle(tr("settings.shutdown", "Matikan komputer saat semua unduhan selesai"),
                       isOn: $vm.settings.shutdownWhenDone)
                Toggle(tr("settings.sleep", "Tidurkan komputer saat semua unduhan selesai"),
                       isOn: $vm.settings.sleepWhenDone)
                note(tr("settings.shutdownNote", "Komputer dimatikan 60 detik setelah selesai (bisa dibatalkan dengan menambah unduhan). Butuh izin Aksesibilitas saat pertama dipakai."))
                row(tr("settings.postShortcut", "Jalankan Shortcut setelah selesai")) {
                    TextField(tr("settings.postShortcutPlaceholder", "Nama Shortcut"), text: $vm.settings.postRunShortcut)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                }
            }

            SettingsCard(tr("settings.section.privacy", "Privasi & file"), icon: "lock") {
                Toggle(tr("settings.applyTags", "Beri tag Finder (kategori + Getto) pada file selesai"),
                       isOn: $vm.settings.applyFinderTags)
                Toggle(tr("settings.incognitoMode", "Mode privat (jangan simpan Riwayat)"),
                       isOn: $vm.settings.incognitoMode)
                note(tr("settings.privacy", "Getto tidak mengirim data apa pun ke server pihak ketiga."))
            }
        }
    }

    // MARK: - Unduhan

    private var downloadsTab: some View {
        page(tr("settings.tab.downloads", "Unduhan"),
             tr("settings.page.downloads", "Paralelisme, percobaan ulang, dan batas kecepatan"),
             icon: "arrow.down.circle") {
            SettingsCard(tr("settings.section.parallel", "Paralelisme"), icon: "square.stack.3d.down.right") {
                stepper(String(format: tr("settings.concurrent", "Unduhan bersamaan: %d"), vm.settings.maxConcurrentDownloads),
                        value: $vm.settings.maxConcurrentDownloads, range: 1...10)
                stepper(String(format: tr("settings.segments", "Segmen per file: %d"), vm.settings.segmentsPerDownload),
                        value: $vm.settings.segmentsPerDownload, range: 1...16)
                Toggle(tr("settings.useURLSession", "Engine URLSession untuk HTTP(S) (HTTP/2–3)"),
                       isOn: $vm.settings.useURLSessionEngine)
                note(tr("settings.useURLSessionNote", "HTTP/2 otomatis dan HTTP/3 bila server mendukung. FTP, SFTP, torrent, dan batas kecepatan per item tetap memakai aria2."))
            }

            SettingsCard(tr("settings.section.retries", "Percobaan ulang"), icon: "arrow.clockwise") {
                stepper(String(format: tr("settings.retry", "Retry unduhan gagal: %d kali"), vm.settings.maxRetryAttempts),
                        value: $vm.settings.maxRetryAttempts, range: 0...5)
                stepper(String(format: tr("settings.engineRetry", "Retry mesin gagal: %d kali"), vm.settings.maxEngineRetryAttempts),
                        value: $vm.settings.maxEngineRetryAttempts, range: 0...5)
                note(tr("settings.retriesNote", "Retry unduhan mengulang satu berkas; retry mesin menyalakan ulang aria2 setelah gagal total."))
                Toggle(tr("settings.validateResume", "Validasi ETag/Last-Modified saat melanjutkan unduhan"),
                       isOn: $vm.settings.validateResume)
                note(tr("settings.validateResumeNote", "Mencegah file tercampur versi bila server mengganti isi berkas di URL yang sama."))
                Toggle(tr("settings.powerSaver", "Hemat daya otomatis saat baterai / hotspot"),
                       isOn: $vm.settings.powerSaverEnabled)
                note(tr("settings.powerSaverNote", "Membatasi unduhan bersamaan menjadi 1 saat memakai baterai, Low Power Mode, atau tethering."))
            }

            SettingsCard(tr("settings.section.speed", "Kecepatan"), icon: "speedometer") {
                row(tr("settings.speedLimit", "Batas kecepatan global (KB/s, 0 = tanpa batas)")) {
                    numberField(nonNegativeInt($vm.settings.globalSpeedLimitKBps), width: 78)
                }
                Toggle(tr("settings.scheduleBandwidth", "Jadwalkan batas kecepatan per jam"),
                       isOn: $vm.settings.bandwidthScheduleEnabled)
                if vm.settings.bandwidthScheduleEnabled {
                    row(tr("settings.window", "Jendela (jam 0–23)")) {
                        HStack(spacing: 6) {
                            TextField("0", value: clampedInt($vm.settings.bandwidthStartHour, 0...23), formatter: NumberFormatter())
                                .multilineTextAlignment(.trailing)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 46)
                            Text("→").foregroundStyle(.secondary)
                            TextField("0", value: clampedInt($vm.settings.bandwidthEndHour, 0...23), formatter: NumberFormatter())
                                .multilineTextAlignment(.trailing)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 46)
                            Text(tr("settings.limit", "Batas KB/s"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 6)
                            TextField("0", value: nonNegativeInt($vm.settings.scheduledSpeedLimitKBps), formatter: NumberFormatter())
                                .multilineTextAlignment(.trailing)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 68)
                        }
                    }
                    note(tr("settings.windowNote", "Contoh 23 → 7 berarti malam sampai pagi. Mode lambat selalu mengalahkan jadwal."))
                }
            }

            SettingsCard(tr("settings.section.duplicates", "Nama berkas bentrok"), icon: "doc.on.doc") {
                row(tr("settings.ifExists", "Jika file sudah ada")) {
                    Picker("", selection: $vm.settings.duplicateBehavior) {
                        Text(tr("settings.exists.rename", "Ganti nama")).tag("rename")
                        Text(tr("settings.exists.overwrite", "Timpa")).tag("overwrite")
                        Text(tr("settings.exists.skip", "Lewati")).tag("skip")
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }
            }

            SettingsCard(tr("settings.section.domains", "Folder per domain"), icon: "folder") {
                DomainRulesEditor(rules: $vm.settings.domainFolderRules)
                note(tr("settings.domainsNote", "Satu aturan per baris: domain=folder. Contoh: youtube.com=Video. Subdomain ikut cocok dengan domain induknya."))
            }
        }
    }

    // MARK: - Video

    private var videoTab: some View {
        page(tr("settings.tab.video", "Video"),
             tr("settings.page.video", "Kualitas, format, dan subtitle default"),
             icon: "play.rectangle") {
            SettingsCard(tr("settings.section.quality", "Kualitas & format"), icon: "film") {
                row(tr("settings.defQuality", "Kualitas default")) {
                    Picker("", selection: $vm.settings.defaultQuality) {
                        ForEach(MediaQuality.allCases, id: \.self) { q in Text(q.label).tag(q) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
                row(tr("settings.defContainer", "Format default")) {
                    Picker("", selection: $vm.settings.defaultContainer) {
                        ForEach(MediaVideoContainer.allCases, id: \.self) { c in Text(c.rawValue.uppercased()).tag(c) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
                row(tr("settings.defCodec", "Codec video default")) {
                    Picker("", selection: $vm.settings.defaultVideoCodec) {
                        ForEach(MediaVideoCodec.allCases, id: \.self) { v in Text(v.label).tag(v) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
                row(tr("settings.audioFormat", "Format audio")) {
                    Picker("", selection: $vm.settings.defaultAudioFormat) {
                        ForEach(MediaAudioFormat.allCases, id: \.self) { a in Text(a.rawValue.uppercased()).tag(a) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
                Toggle(tr("settings.audioOnlyDefault", "Audio saja sebagai default"),
                       isOn: $vm.settings.defaultAudioOnly)
            }

            SettingsCard(tr("settings.section.naming", "Nama berkas"), icon: "textformat") {
                Toggle(tr("settings.includeVideoID", "Tambahkan ID video di nama file"),
                       isOn: $vm.settings.includeVideoIDInFilename)
                    .help(tr("settings.includeVideoID.note", "Contoh: Judul Video [dQw4w9WgXcQ].mp4. Matikan agar nama file hanya judul."))
            }

            SettingsCard(tr("settings.section.cookies", "Cookie & subtitle"), icon: "key") {
                row(tr("settings.cookiesFromBrowser", "Cookie browser otomatis (video)")) {
                    Picker("", selection: $vm.settings.cookiesFromBrowser) {
                        Text(tr("settings.cookiesFromBrowser.off", "Mati")).tag("")
                        Text("Chrome").tag("chrome")
                        Text("Chromium").tag("chromium")
                        Text("Brave").tag("brave")
                        Text("Edge").tag("edge")
                        Text("Firefox").tag("firefox")
                        Text("Safari").tag("safari")
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
                note(tr("settings.cookiesFromBrowser.note", "Untuk link yang ditempel manual (tanpa lewat ekstensi). Butuh akses keychain sekali."))
                Divider().opacity(0.5)
                row(tr("settings.defaultSubtitle", "Bahasa subtitle default")) {
                    HStack(spacing: 8) {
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
                        .frame(width: 110)
                        Toggle(tr("add.embed", "Embed"), isOn: $vm.settings.defaultEmbedSubtitle)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
            }

            SettingsCard(tr("settings.section.engine", "Mesin yt-dlp"), icon: "gearshape.2") {
                engineUpdateRow
            }
        }
        .onAppear { vm.checkYtDlpVersion() }
    }

    private var engineUpdateRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button(tr("settings.updateEngine", "Perbarui mesin yt-dlp")) { vm.updateYtDlp() }
                    .noFocusRing()
                    .disabled(vm.isUpdatingEngine)
                if vm.isUpdatingEngine {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(tr("settings.updateEngine.running", "Memperbarui yt-dlp…"))
                }
                Text(vm.ytDlpVersion)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            if let engineError = vm.engineError {
                Text(engineError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
    }

    // MARK: - Torrent

    private var torrentTab: some View {
        page(tr("settings.tab.torrent", "Torrent"),
             tr("settings.page.torrent", "Port, batas kecepatan, dan seeding"),
             icon: "arrow.left.arrow.right.circle") {
            SettingsCard(tr("settings.section.connection", "Koneksi"), icon: "network") {
                row(tr("settings.inPort", "Port masuk")) {
                    TextField("port", value: torrentPortBinding, formatter: NumberFormatter())
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 78)
                }
                if portInputError {
                    Text(tr("err.badTorrentPort", "Port torrent tidak valid (harus 1–65535)."))
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
                Toggle(tr("settings.dht", "DHT"), isOn: $vm.settings.torrentDHT)
                Toggle(tr("settings.pex", "Peer Exchange (PEX)"), isOn: $vm.settings.torrentPEX)
                Toggle(tr("settings.encryption", "Enkripsi"), isOn: $vm.settings.torrentEncryption)
            }

            SettingsCard(tr("settings.section.speed", "Kecepatan"), icon: "speedometer") {
                row(tr("settings.dlLimit", "Batas unduh (KB/s, 0 = tanpa batas)")) {
                    numberField(nonNegativeInt($vm.settings.torrentDownloadLimitKBps), width: 78)
                }
                row(tr("settings.ulLimit", "Batas unggah (KB/s, 0 = tanpa batas)")) {
                    numberField(nonNegativeInt($vm.settings.torrentUploadLimitKBps), width: 78)
                }
            }

            SettingsCard(tr("settings.section.seeding", "Seeding & integrasi sistem"), icon: "lock.shield") {
                row(tr("settings.seedRatio", "Batas rasio seeding")) {
                    TextField("1.0", value: nonNegativeDouble($vm.settings.torrentSeedRatioLimit), formatter: NumberFormatter())
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 78)
                }
                Divider().opacity(0.5)
                Toggle(tr("settings.handleMagnet", "Tangani magnet link"),
                       isOn: $vm.settings.handleMagnetLinksEnabled)
                Toggle(tr("settings.handleTorrent", "Tangani file .torrent"),
                       isOn: $vm.settings.handleTorrentFilesEnabled)
            }
        }
    }

    // MARK: - Jaringan

    private var networkTab: some View {
        page(tr("settings.tab.network", "Jaringan"),
             tr("settings.page.network", "Autentikasi HTTP dan proxy"),
             icon: "network") {
            SettingsCard(tr("settings.section.auth", "Autentikasi"), icon: "person.badge.key") {
                row(tr("settings.cookies", "Cookie")) {
                    TextField("", text: $vm.settings.cookies)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 280)
                }
                row(tr("settings.username", "Username (basic auth)")) {
                    TextField("", text: $vm.settings.httpUsername)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                }
                row(tr("settings.password", "Password")) {
                    SecureField("", text: $vm.settings.httpPassword)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                }
                note(tr("settings.headersNote", "Header kustom per unduhan diisi lewat sheet Tambah → Lanjutan."))
            }

            SettingsCard(tr("settings.section.proxy", "Proxy"), icon: "globe.europe.africa") {
                Toggle(tr("settings.proxyEnable", "Gunakan proxy (HTTP/SOCKS)"),
                       isOn: $vm.settings.proxyEnabled)
                TextField(tr("settings.proxyAddress", "Alamat proxy, cth. socks5://127.0.0.1:1080"),
                          text: $vm.settings.proxyAddress)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                    .textSelection(.enabled)
                    .disabled(!vm.settings.proxyEnabled)
                note(tr("settings.proxyNote", "Berlaku untuk unduhan baru. Kosongkan alamat untuk memakai proxy sistem."))
            }
        }
    }

    // MARK: - Browser

    private var browserTab: some View {
        page(tr("settings.tab.browser", "Browser"),
             tr("settings.page.browser", "Sambungkan ekstensi Chrome dan Firefox"),
             icon: "puzzlepiece.extension") {
            SettingsCard(tr("settings.section.status", "Status integrasi"), icon: "checkmark.seal") {
                row(tr("settings.extStatus", "Host native")) {
                    Text(vm.nativeHostStatus)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                row(tr("browser.firefox", "Firefox")) {
                    Text(vm.firefoxInstalled
                         ? tr("browser.installed", "Terpasang")
                         : tr("browser.notInstalled", "Belum dipasang"))
                        .font(.callout)
                        .foregroundStyle(vm.firefoxInstalled ? Color.green : Color.secondary)
                }
            }

            SettingsCard(tr("settings.section.install", "ID ekstensi & pemasangan"), icon: "link") {
                row(tr("settings.extID", "ID Ekstensi Chrome")) {
                    TextField("", text: $extensionID)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: 300)
                }
                HStack(spacing: 8) {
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
                            .noFocusRing()
                            .disabled(true)
                            .help(tr("settings.openFolder.missing", "Folder chrome-extension tidak dibundel dalam aplikasi ini."))
                    }
                    Spacer(minLength: 0)
                }
                if !vm.installResult.isEmpty {
                    Text(String(format: tr("settings.installedBrowsers", "Terpasang untuk: %@"),
                                vm.installResult.joined(separator: ", ")))
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                if let err = vm.installError {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
                if extensionFolderURL == nil {
                    note(tr("settings.openFolder.missing", "Folder chrome-extension tidak dibundel dalam aplikasi ini."))
                }
                Divider().opacity(0.5)
                note(tr("settings.browserHelp", "Pasang ekstensi: chrome://extensions → Developer mode → Load unpacked → pilih folder chrome-extension. Masukkan ID ekstensi ke kolom di atas, lalu klik Pasang integrasi."))
            }
        }
        .onAppear {
            vm.refreshNativeHostStatus()
            extensionID = NativeHostInstaller.savedExtensionID
        }
    }

    // MARK: - Lanjutan

    private var advancedTab: some View {
        page(tr("settings.tab.advanced", "Lanjutan"),
             tr("settings.page.advanced", "Diagnostik, penamaan, dan pemeliharaan"),
             icon: "wrench.and.screwdriver") {
            SettingsCard(tr("settings.section.diagnostics", "Diagnostik"), icon: "stethoscope") {
                HStack(spacing: 8) {
                    Button(tr("settings.showLog", "Tampilkan Log")) { Logger.revealLog() }
                        .noFocusRing()
                    Button(showInlineLog
                           ? tr("settings.hideInlineLog", "Sembunyikan Log")
                           : tr("settings.showInlineLog", "Lihat Log di Aplikasi")) {
                        showInlineLog.toggle()
                    }
                    .noFocusRing()
                    Spacer(minLength: 0)
                }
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
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            SettingsCard(tr("settings.section.naming", "Penamaan berkas"), icon: "textformat") {
                TextField(tr("settings.template", "Template nama file (opsional)"),
                          text: $vm.settings.filenameTemplate)
                    .textFieldStyle(.roundedBorder)
                note(tr("settings.templateNote", "Placeholder: {filename}, {title}, {site}, {date}, {quality}, {id}."))
            }

            SettingsCard(tr("settings.section.maintenance", "Pemeliharaan"), icon: "exclamationmark.triangle") {
                row(tr("settings.historyLabel", "Riwayat unduhan")) {
                    Button(tr("settings.clearHistory", "Hapus riwayat unduhan")) {
                        QueueManager.shared.clearHistory()
                    }
                    .noFocusRing()
                }
                row(tr("settings.queueLabel", "Antrean")) {
                    Button(tr("settings.resetQueue", "Reset antrean (hapus semua)")) {
                        showResetConfirm = true
                    }
                    .noFocusRing()
                    .tint(.red)
                }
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
            }

            note(tr("settings.sandboxNote", "Sandbox: nonaktif. Hardened Runtime: aktif. Binary pendukung ditandatangani di dalam bundle."))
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

// MARK: - Kartu

/// Kartu bergaya "glass": judul kecil berikon, lalu isi baris pengaturan.
private struct SettingsCard<Content: View>: View {
    let title: String
    let icon: String
    let content: Content

    init(_ title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        )
    }
}

// MARK: - Editor aturan folder per domain

/// Editor teks sederhana `domain=folder` per baris. Nilai baru diterapkan saat
/// "Simpan" agar mengetik tidak memicu penyimpanan ulang setiap huruf.
private struct DomainRulesEditor: View {
    @Binding var rules: [String: String]
    @State private var text: String = ""
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $text)
                .font(.system(.caption, design: .monospaced))
                .frame(minHeight: 80, maxHeight: 140)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.3))
                )
            HStack {
                Text(tr("settings.domainsFormat", "Format: domain=folder, satu per baris"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(tr("settings.domainsSave", "Simpan")) {
                    rules = Self.parse(text)
                }
                .noFocusRing()
            }
            if !rules.isEmpty {
                Text(rules.map { "\($0.key) → \($0.value)" }.sorted().joined(separator: "  •  "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            text = Self.render(rules)
        }
        .onChange(of: rules) { newValue in
            // Perubahan dari luar (mis. reset pengaturan) → sinkronkan teks.
            if Self.parse(text) != newValue { text = Self.render(newValue) }
        }
    }

    static func parse(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !value.isEmpty else { continue }
            out[key] = value
        }
        return out
    }

    static func render(_ rules: [String: String]) -> String {
        rules.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "\n")
    }
}
