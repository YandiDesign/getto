import SwiftUI

// MARK: - Panel kanan: informasi item terpilih (toolbar kini ada di WindowGroup)

struct DetailPanel: View {
    let item: DownloadItem?
    @ObservedObject var queue: QueueManager
    @Binding var showAdd: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let item = item {
                detailContent(item)
            } else {
                emptyContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Empty state ala desain

    private var emptyContent: some View {
        VStack {
            Spacer()
            ZStack {
                ZStack {
                    RoundedRectangle(cornerRadius: 34, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .frame(width: 128, height: 128)
                        .overlay(
                            RoundedRectangle(cornerRadius: 34, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.55), lineWidth: 1.5)
                        )
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                        .frame(width: 104, height: 104)
                    Image(systemName: "arrow.down")
                        .font(gettoFont(52, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            .padding(.bottom, 26)
            .accessibilityHidden(true)

            Text(NSLocalizedString("detail.ready.title", value: "Siap untuk diunduh", comment: ""))
                .font(.title3.weight(.bold))
            Text(NSLocalizedString("detail.ready.body", value: "Tempel link, pilih file, dan mulai unduh.\nSemua dalam satu tempat.", comment: ""))
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 2)

            Button {
                // Quick-paste selalu lewat AddDownloadSheet supaya video
                // mendapat pratinjau & pilihan kualitas.
                pasteLink()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "link")
                        .font(gettoFont(13, weight: .semibold))
                    Text(NSLocalizedString("detail.ready.paste", value: "Tempel Link", comment: ""))
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .background(Color.blue.gradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: Color.blue.opacity(0.5), radius: 12, y: 5)
            }
            .buttonStyle(.plain)
            .noFocusRing()
            .padding(.top, 14)

            Spacer()
            speedCard
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
        }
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
        return HStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.bottom.50percent")
                .font(gettoFont(16))
                .foregroundColor(.secondary)
                .frame(width: 30, height: 30)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(NSLocalizedString("speed.now", value: "Kecepatan saat ini", comment: ""))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text(formatSpeed(total))
                    .font(gettoFont(13.5, weight: .bold, design: .rounded))
            }
            Spacer(minLength: 8)
            SpeedSparkline(samples: queue.speedHistory)
                .frame(width: 90, height: 30)
        }
        .padding(12)
        .glassCard(radius: 16, tint: .blue, showStroke: false)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(NSLocalizedString("speed.now", value: "Kecepatan saat ini", comment: "")): \(formatSpeed(total))")
    }

    // MARK: - Detail item terpilih

    private func detailContent(_ item: DownloadItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    FileTile(fileName: item.fileName, size: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.fileName)
                            .font(.headline)
                            .lineLimit(2)
                        statusPill(item.status)
                        if item.status != .completed {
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
                            .frame(width: 190)
                        }
                    }
                    Spacer()
                }
                .padding(14)
                .glassCard(tint: .accentColor, showStroke: false)

                // Statistik
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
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
            .padding(16)
        }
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
