import SwiftUI

// MARK: - Panel kanan: utilitas aplikasi + informasi item terpilih

struct DetailPanel: View {
    let item: DownloadItem?
    @ObservedObject var queue: QueueManager
    /// Panel lebih sempit dari 300 pt: padding, ikon, dan sparkline dipadatkan.
    var compact: Bool = false

    @AppStorage("getto.appearance") private var appearance: String = "system"
    @State private var showActions = false
    @State private var showShutdownConfirm = false

    private let contentMaxWidth: CGFloat = 440

    var body: some View {
        VStack(spacing: 0) {
            utilityBar
            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 1)

            if let item = item {
                detailContent(item)
            } else {
                emptyContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            // Veil tipis: panel kanan terbaca sebagai panel, bukan latar bebas.
            // Latar utama sudah dipasang CompactRootView; memasang AppBackground
            // lagi di sini menggandakan material blur.
            Color.primary.opacity(0.018)
        )
        .alert(NSLocalizedString("shutdown.confirm.title", value: "Matikan komputer setelah selesai?", comment: ""),
               isPresented: $showShutdownConfirm) {
            Button(NSLocalizedString("common.cancel", value: "Batal", comment: ""), role: .cancel) {}
            Button(NSLocalizedString("shutdown.confirm.arm", value: "Aktifkan", comment: "")) {
                queue.settings.shutdownWhenDone = true
            }
        } message: {
            Text(NSLocalizedString("shutdown.confirm.message", value: "Komputer akan dimatikan 60 detik setelah semua unduhan selesai. Tambahkan unduhan baru untuk membatalkan.", comment: ""))
        }
    }

    // MARK: - Strip utilitas (menggantikan toolbar jendela)

    /// Menu tema, pengaturan, dan aksi unduhan tinggal di panel kanan supaya
    /// titlebar tetap bersih dan tidak berebut ruang dengan judul daftar.
    private var utilityBar: some View {
        HStack(spacing: 6) {
            UtilityIconButton(systemImage: "plus",
                              help: NSLocalizedString("menu.add", value: "Tambah Unduhan…", comment: "")) {
                NotificationCenter.default.post(name: .gettoOpenAddSheet, object: nil)
            }
            UtilityIconButton(systemImage: "link",
                              help: NSLocalizedString("quickpaste", value: "Tempel link dari clipboard", comment: "")) {
                pasteLink()
            }

            Spacer(minLength: 10)

            UtilityIconButton(systemImage: appearanceIcon,
                              help: NSLocalizedString("appearance.title", value: "Tampilan", comment: "")) {
                cycleAppearance()
            }
            UtilityIconButton(systemImage: "gearshape",
                              help: NSLocalizedString("settings.title", value: "Pengaturan", comment: "")) {
                NotificationCenter.default.post(name: .gettoOpenSettings, object: nil)
            }
            actionsButton
        }
        // Sejajar dengan tepi kartu di bawahnya, bukan menggantung di 10 pt.
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var actionsButton: some View {
        UtilityIconButton(systemImage: "ellipsis",
                          help: NSLocalizedString("toolbar.more", value: "Aksi unduhan", comment: "")) {
            showActions.toggle()
        }
        .popover(isPresented: $showActions, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                panelActionRow("pause.fill",
                               NSLocalizedString("menu.pauseAll", value: "Jeda Semua", comment: "")) {
                    queue.pauseAll()
                }
                panelActionRow("play.fill",
                               NSLocalizedString("menu.resumeAll", value: "Lanjutkan Semua", comment: "")) {
                    queue.resumeAll()
                }
                Divider().padding(.vertical, 3)
                panelActionRow("checkmark.circle",
                               NSLocalizedString("menu.clearDone", value: "Hapus yang Selesai", comment: "")) {
                    queue.clearCompleted()
                }
                Divider().padding(.vertical, 3)
                Toggle(NSLocalizedString("slowmode", value: "Mode lambat (1 KB/s)", comment: ""),
                       isOn: $queue.slowMode)
                    .font(gettoFont(12.5))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                Toggle(NSLocalizedString("shutdown.toggle", value: "Matikan otomatis saat selesai", comment: ""),
                       isOn: Binding(
                        get: { queue.settings.shutdownWhenDone },
                        set: { on in
                            if on {
                                showActions = false
                                showShutdownConfirm = true
                            } else {
                                queue.settings.shutdownWhenDone = false
                            }
                        }))
                    .font(gettoFont(12.5))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .padding(8)
            .frame(minWidth: 230)
        }
    }

    private func panelActionRow(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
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

    // MARK: - Empty state ala desain

    private var emptyContent: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 0) {
                        Spacer(minLength: 12)
                        emptyHero
                        Spacer(minLength: 12)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: max(0, geo.size.height - (compact ? 68 : 78)))
                }
                .scrollIndicators(.hidden)

                speedCard
                    .frame(maxWidth: contentMaxWidth)
                    .padding(.horizontal, compact ? 10 : 16)
                    .padding(.bottom, compact ? 10 : 16)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var emptyHero: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: compact ? 22 : 26, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .frame(width: compact ? 74 : 92, height: compact ? 74 : 92)
                    .overlay(
                        RoundedRectangle(cornerRadius: compact ? 22 : 26, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    )
                Image(systemName: "arrow.down")
                    .font(gettoFont(compact ? 28 : 34, weight: .semibold))
                    .foregroundColor(.accentColor)
            }
            .padding(.bottom, compact ? 14 : 18)
            .accessibilityHidden(true)

            Text(NSLocalizedString("detail.ready.title", value: "Siap untuk diunduh", comment: ""))
                .font(gettoFont(compact ? 16 : 18, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(NSLocalizedString("detail.ready.body", value: "Tempel link, pilih file, dan mulai unduh.\nSemua dalam satu tempat.", comment: ""))
                .font(gettoFont(compact ? 11.5 : 12.5))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)

            Button {
                // Quick-paste selalu lewat AddDownloadSheet supaya video
                // mendapat pratinjau & pilihan kualitas.
                pasteLink()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "link")
                        .font(gettoFont(12, weight: .semibold))
                    Text(NSLocalizedString("detail.ready.paste", value: "Tempel Link", comment: ""))
                        .font(gettoFont(12.5, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 18)
                .frame(height: 36)
                .background(Color.accentColor.gradient,
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .shadow(color: Color.accentColor.opacity(0.30), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .noFocusRing()
            .padding(.top, 15)
        }
        .frame(maxWidth: 320)
        .padding(.horizontal, compact ? 14 : 20)
    }

    /// Kirim teks clipboard (bila ada) lewat NotificationCenter; GettoApp
    /// meneruskannya ke AddDownloadSheet. Jangan pernah memanggil
    /// `queue.addLinks` langsung di sini — itu melewati preview video.
    private func pasteLink() {
        let urls = ClipboardService.urlsInClipboard()
        NotificationCenter.default.post(name: .gettoOpenAddSheet,
                                        object: urls.isEmpty ? nil : urls.joined(separator: "\n"))
    }

    private var speedCard: some View {
        let total = queue.items
            .filter { $0.status == .downloading }
            .reduce(Int64(0)) { $0 + $1.speedBytesPerSec }
        return HStack(spacing: compact ? 8 : 10) {
            Image(systemName: "gauge.with.dots.needle.bottom.50percent")
                .font(gettoFont(compact ? 12.5 : 14))
                .foregroundColor(.accentColor)
                .frame(width: compact ? 24 : 28, height: compact ? 24 : 28)
                .background(Color.accentColor.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                Text(NSLocalizedString("speed.now", value: "Kecepatan saat ini", comment: ""))
                    .font(gettoFont(10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(formatSpeed(total))
                    .font(gettoFont(compact ? 12 : 13, weight: .semibold, design: .rounded))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            if !compact {
                SpeedSparkline(samples: queue.speedHistory, color: .accentColor)
                    .frame(width: 72, height: 22)
                    .opacity(total > 0 ? 1 : 0.35)
            }
        }
        .padding(.horizontal, compact ? 9 : 12)
        .padding(.vertical, compact ? 7 : 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(NSLocalizedString("speed.now", value: "Kecepatan saat ini", comment: "")): \(formatSpeed(total))")
    }

    // MARK: - Detail item terpilih

    private func detailContent(_ item: DownloadItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                detailHeader(item)

                // Statistik
                LazyVGrid(columns: compact
                          ? [GridItem(.flexible())]
                          : [GridItem(.flexible()), GridItem(.flexible())],
                          spacing: 10) {
                    statTile(NSLocalizedString("detail.size", value: "Ukuran", comment: ""),
                             "\(formatBytes(item.downloadedBytes)) / \(formatBytes(item.totalBytes))")
                    statTile(NSLocalizedString("detail.progress", value: "Progres", comment: ""),
                             String(format: "%.1f%%", item.progress * 100))
                    statTile(NSLocalizedString("detail.speed", value: "Kecepatan", comment: ""),
                             formatSpeed(item.speedBytesPerSec))
                    statTile(NSLocalizedString("detail.eta", value: "ETA", comment: ""), formatETA(item.etaSeconds))
                    if item.isTorrent {
                        statTile(NSLocalizedString("detail.seeds", value: "Seeds", comment: ""), "\(item.numSeeds)")
                        statTile(NSLocalizedString("detail.peers", value: "Peers", comment: ""), "\(item.numPeers)")
                        statTile(NSLocalizedString("detail.upload", value: "Upload", comment: ""), formatSpeed(item.uploadSpeed))
                        statTile(NSLocalizedString("detail.ratio", value: "Ratio", comment: ""), String(format: "%.2f", item.ratio))
                    }
                }

                if let phase = item.phaseDescription, item.isMedia || item.isTorrent {
                    Text(phase)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassCard(radius: 12, showStroke: false)
                }
                if let err = item.errorMessage, item.status == .failed {
                    Text(err)
                        .font(.subheadline)
                        .foregroundColor(.red)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassCard(radius: 12, showStroke: false)
                }
                if let warning = item.securityWarning, !warning.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.shield.fill")
                        Text(warning)
                    }
                    .font(.subheadline)
                    .foregroundColor(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .glassCard(radius: 12, showStroke: false)
                }

                // Aksi
                VStack(spacing: 8) {
                    if item.status == .completed {
                        actionButton(icon: "magnifyingglass", title: NSLocalizedString("detail.finder", value: "Tampilkan di Finder", comment: "")) {
                            NSWorkspace.shared.selectFile(item.destinationPath, inFileViewerRootedAtPath: (item.destinationPath as NSString).deletingLastPathComponent)
                        }
                        actionButton(icon: "eye", title: NSLocalizedString("menu.quickLook", value: "Quick Look", comment: "")) {
                            _ = QuickLookService.shared.toggle(urls: [URL(fileURLWithPath: item.destinationPath)])
                        }
                        actionButton(icon: "doc.on.doc", title: NSLocalizedString("detail.copyLink", value: "Salin Link", comment: "")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(item.urlString, forType: .string)
                        }
                    }
                    if item.status == .failed {
                        actionButton(icon: "arrow.clockwise", title: NSLocalizedString("common.retry", value: "Coba Lagi", comment: "")) {
                            queue.retry(item)
                        }
                    }
                    if item.kind != .torrent, item.status == .failed || item.status == .paused {
                        actionButton(icon: "arrow.triangle.2.circlepath", title: NSLocalizedString("menu.refreshLink", value: "Perbarui Link…", comment: "")) {
                            queue.beginLinkRefresh(item)
                        }
                    }
                    if item.status == .downloading || item.status == .queued || item.status == .seeding {
                        actionButton(icon: "pause.fill", title: NSLocalizedString("menu.pause", value: "Pause", comment: "")) { queue.pause(item) }
                    }
                    if item.status == .paused {
                        actionButton(icon: "play.fill", title: NSLocalizedString("menu.resume", value: "Resume", comment: "")) { queue.resume(item) }
                    }
                }

                scheduleLimitsSection(item)

                // Sumber: situs asal + link berkas + file lokal
                VStack(alignment: .leading, spacing: 8) {
                    Text(NSLocalizedString("detail.source", value: "Sumber", comment: ""))
                        .font(.subheadline.weight(.semibold))
                    sourceRow(
                        icon: "globe",
                        title: NSLocalizedString("detail.website", value: "Situs web", comment: ""),
                        value: item.websiteHost,
                        action: {
                            if let url = URL(string: item.urlString) { NSWorkspace.shared.open(url) }
                        }
                    )
                    sourceRow(
                        icon: "link",
                        title: NSLocalizedString("detail.fileLink", value: "Link berkas", comment: ""),
                        value: item.urlString,
                        action: {
                            if let url = URL(string: item.urlString) { NSWorkspace.shared.open(url) }
                        }
                    )
                    sourceRow(
                        icon: "folder",
                        title: NSLocalizedString("detail.localFile", value: "File lokal", comment: ""),
                        value: item.destinationPath,
                        action: {
                            NSWorkspace.shared.selectFile(item.destinationPath, inFileViewerRootedAtPath: (item.destinationPath as NSString).deletingLastPathComponent)
                        }
                    )
                }
                .padding(14)
                .glassCard(showStroke: false)
            }
            .frame(maxWidth: contentMaxWidth)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func detailHeader(_ item: DownloadItem) -> some View {
        // Judul + status di samping ikon, prioritas turun ke baris sendiri
        // sehingga nama file dan label tidak berebut ruang di panel sempit.
        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            HStack(alignment: .top, spacing: compact ? 10 : 12) {
                FileTile(fileName: item.fileName, size: compact ? 42 : 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.fileName)
                        .font(.headline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    statusPill(item.status)
                }
                Spacer(minLength: 0)
            }
            if item.status != .completed {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("detail.priority", value: "Prioritas", comment: ""))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    priorityPicker(item)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(compact ? 12 : 14)
        .glassCard(tint: .accentColor, showStroke: false)
    }

    private func priorityPicker(_ item: DownloadItem) -> some View {
        Picker(NSLocalizedString("detail.priority", value: "Prioritas", comment: ""),
               selection: Binding(
                get: { item.priority },
                set: { queue.setPriority([item], priority: $0) }
               )) {
            Text(NSLocalizedString("priority.high", value: "Tinggi", comment: "")).tag(0)
            Text(NSLocalizedString("priority.normal", value: "Normal", comment: "")).tag(1)
            Text(NSLocalizedString("priority.low", value: "Rendah", comment: "")).tag(2)
        }
        .pickerStyle(.segmented)
    }

    // MARK: - Jadwal & Batas

    /// Edit memakai method QueueManager yang sudah ada (schedule /
    /// setSpeedLimit / setChecksum / applyMediaOptions). Header hanya bisa
    /// ditampilkan: QueueManager tidak punya setter header per item.
    private func scheduleLimitsSection(_ item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(NSLocalizedString("detail.scheduleLimits", value: "Jadwal & Batas", comment: ""))
                .font(.subheadline.weight(.semibold))

            HStack {
                Toggle(NSLocalizedString("schedule.custom", value: "Jadwalkan…", comment: ""), isOn: Binding(
                    get: { item.startAt != nil },
                    set: { on in queue.schedule(item, at: on ? Date().addingTimeInterval(3600) : nil) }
                ))
                Spacer()
            }
            if item.startAt != nil {
                DatePicker(NSLocalizedString("schedule.title", value: "Waktu mulai", comment: ""),
                           selection: Binding(
                            get: { item.startAt ?? Date() },
                            set: { queue.schedule(item, at: $0) }),
                           displayedComponents: [.date, .hourAndMinute])
            }
            HStack {
                Text(NSLocalizedString("item.speedLimit", value: "Batas kecepatan (KB/s, 0 = global)", comment: ""))
                    .font(.caption)
                TextField("0", value: Binding(
                    get: { item.speedLimitKBps },
                    set: { queue.setSpeedLimit(item, kbps: max(0, $0)) }), formatter: NumberFormatter())
                    .frame(width: 80)
            }
            HStack {
                Text(NSLocalizedString("add.checksumHint", value: "Checksum (md5:… atau sha256:…)", comment: ""))
                    .font(.caption)
                TextField("", text: Binding(
                    get: { item.expectedChecksum ?? "" },
                    set: { queue.setChecksum([item], raw: $0) }))
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
            }
            HStack {
                Text(NSLocalizedString("add.quality", value: "Kualitas", comment: ""))
                    .font(.caption).frame(width: 70, alignment: .leading)
                Picker("", selection: Binding(
                    get: { item.mediaOptions?.quality ?? queue.settings.defaultQuality },
                    set: { q in
                        var opts = item.mediaOptions ?? MediaOptions()
                        opts.quality = q
                        queue.applyMediaOptions(ids: [item.id], options: opts)
                    })) {
                    ForEach(MediaQuality.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
            }
            Toggle(NSLocalizedString("add.audioOnly", value: "Audio saja", comment: ""), isOn: Binding(
                get: { item.mediaOptions?.audioOnly ?? queue.settings.defaultAudioOnly },
                set: { on in
                    var opts = item.mediaOptions ?? MediaOptions()
                    opts.audioOnly = on
                    queue.applyMediaOptions(ids: [item.id], options: opts)
                }
            ))
            .font(.caption)
            if !item.headers.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("detail.headers", value: "Header kustom", comment: ""))
                        .font(.caption2).foregroundColor(.secondary)
                    Text(item.headers.map { "\($0.key): \($0.value)" }.joined(separator: "\n"))
                        .font(.caption2).foregroundColor(.secondary)
                        .lineLimit(3).textSelection(.enabled)
                }
            }
        }
        .padding(14)
        .glassCard(showStroke: false)
    }

    private func sourceRow(icon: String, title: String, value: String, action: @escaping () -> Void) -> some View {
        Group {
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                EmptyView()
            } else {
                Button(action: action) {
                    HStack(spacing: 8) {
                        Image(systemName: icon)
                            .font(.caption.weight(.medium))
                            .foregroundColor(.blue)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(title).font(.caption2).foregroundColor(.secondary)
                            Text(value)
                                .font(.subheadline)
                                .foregroundColor(.blue)
                                .underline()
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 8)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .accessibilityLabel("\(title): \(value)")
            }
        }
    }

    private func statusPill(_ status: DownloadStatus) -> some View {
        let (text, color): (String, Color) = {
            switch status {
            case .downloading: return (NSLocalizedString("status.downloading", value: "Mengunduh", comment: ""), .blue)
            case .queued: return (NSLocalizedString("status.queued", value: "Menunggu", comment: ""), .orange)
            case .paused: return (NSLocalizedString("status.paused", value: "Jeda", comment: ""), .orange)
            case .completed: return (NSLocalizedString("status.done", value: "Selesai", comment: ""), .blue)
            case .failed: return (NSLocalizedString("status.failed", value: "Gagal", comment: ""), .red)
            case .seeding: return (NSLocalizedString("status.seeding", value: "Seeding", comment: ""), .purple)
            }
        }()
        return Text(text)
            .font(.caption.weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.gradient, in: Capsule())
            .shadow(color: color.opacity(0.4), radius: 5, y: 2)
    }

    private func statTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2).foregroundColor(.secondary)
            Text(value)
                .font(gettoFont(13, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassCard(radius: 14, showStroke: false)
    }

    private func actionButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: icon)
                    .font(gettoFont(13, weight: .semibold))
                    .frame(width: 22)
                Text(title).font(.subheadline)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassCard(radius: 12, showStroke: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .accessibilityLabel(title)
    }
}
