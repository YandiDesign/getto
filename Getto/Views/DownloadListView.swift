import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Inisial sort tabel dipisah supaya ekspresi `@State` tetap sederhana
/// (type-checker Swift 5 mudah timeout pada literal generik panjang).
private let gettoDefaultTableSort: [KeyPathComparator<DownloadRowModel>] = {
    let comparator = KeyPathComparator<DownloadRowModel>(\.createdAt, order: .reverse)
    return [comparator]
}()

// MARK: - Kolom daftar: searchable, filter lanjutan, kartu/grid/tabel

struct DownloadListView: View {
    @ObservedObject var queue: QueueManager
    @ObservedObject var vm: DownloadListViewModel
    @Binding var selectedId: UUID?

    /// Lebar baca maksimum agar kartu tidak melar di jendela ultrawide.
    private let contentMaxWidth: CGFloat = 920

    /// UndoManager asli window macOS 13: ⌘Z / Edit → Undo memanggil jalur
    /// yang sama dengan tombol "Urungkan" di toast.
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showBulkDelete = false
    /// Snapshot item yang akan dihapus, diambil saat tombol ditekan.
    @State private var pendingDelete: [DownloadItem] = []
    @FocusState private var searchFocused: Bool
    @State private var showFilter = false

    // MARK: - Undo hapus dari daftar (bukan hapus file)
    @State private var undoSnapshot: [DownloadItem] = []
    /// Keanggotaan Riwayat saat penghapusan — ini yang dulu hilang saat undo.
    @State private var undoHistoryIDs: Set<UUID> = []
    @State private var undoToHistory = false
    @State private var showUndoToast = false
    /// Token unik per toast: menggantinya membatalkan timer lama via `.task(id:)`.
    @State private var undoToken = 0

    /// Sort kolom tabel kompak (disimpan lokal selama window hidup).
    @State private var tableSort: [KeyPathComparator<DownloadRowModel>] = gettoDefaultTableSort

    /// Monitor mouse-up: akhiri pembekuan UI saat drag selesai/dibatalkan.
    @State private var mouseUpMonitor: Any?

    private var actions: DownloadRowActions { .shared }

    var body: some View {
        let source = vm.selection == .history ? queue.history : queue.items
        let listItems = vm.displayItems(for: source)
        let models = listItems.map(DownloadRowModel.init)

        VStack(alignment: .leading, spacing: 12) {
            engineBanner
            header(count: models.count)
            if vm.hasAdvancedFilters {
                activeFilterSummary
                    .frame(maxWidth: contentMaxWidth)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
            }
            content(models: models)
            bottomAreas(source: source)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: vm.selectionMode)
        .onReceive(NotificationCenter.default.publisher(for: .gettoFocusSearch)) { _ in
            searchFocused = true
        }
        .sheet(isPresented: $showBulkDelete) {
            DeleteDownloadsSheet(
                targets: pendingDelete,
                onDeleteFiles: { removeItems(pendingDelete, deleteFiles: true) },
                onRemoveFromList: { removeItems(pendingDelete, deleteFiles: false) }
            )
        }
        .onChange(of: source) { newValue in vm.refreshDisplayItems(newValue) }
        .onChange(of: vm.searchText) { _ in vm.refreshDisplayItems(source) }
        .onChange(of: vm.selection) { newValue in
            vm.refreshDisplayItems(source)
            if newValue == .history { vm.exitSelectionMode() }
        }
        .onChange(of: vm.sortOrder) { _ in vm.refreshDisplayItems(source) }
        .onChange(of: vm.filterSite) { _ in vm.refreshDisplayItems(source) }
        .onChange(of: vm.filterFromDate) { _ in vm.refreshDisplayItems(source) }
        .onChange(of: vm.filterToDate) { _ in vm.refreshDisplayItems(source) }
        .onChange(of: vm.filterMinSize) { _ in vm.refreshDisplayItems(source) }
        .onChange(of: vm.filterMaxSize) { _ in vm.refreshDisplayItems(source) }
        .onChange(of: queue.items) { newValue in
            if vm.selection != .history { vm.pruneSelection(newValue) }
        }
        .onChange(of: queue.history) { newValue in
            if vm.selection == .history { vm.pruneSelection(newValue) }
        }
        .onChange(of: vm.selectedIds) { ids in
            // `ids` adalah Set: urutkan agar panel detail tidak menampilkan
            // item acak setiap kali seleksi berubah.
            if vm.layout == .table, !vm.selectionMode,
               let first = ids.sorted(by: { $0.uuidString < $1.uuidString }).first {
                selectedId = first
            }
        }
        .onAppear {
            vm.refreshDisplayItems(source)
            if vm.selection == .history { vm.exitSelectionMode() }
            // Lepas tombol mouse = drag selesai/dibatalkan. Daftar langsung
            // hidup lagi, termasuk saat drag dibatalkan dengan Esc.
            if mouseUpMonitor == nil {
                mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyDown]) { event in
                    // Drag bisa berakhir tanpa mouse-up (Esc). Tanpa cabang ini
                    // UI antrean tetap beku sampai klik berikutnya.
                    if event.type == .keyDown && event.keyCode != 53 { return event }
                    UiFreeze.shared.end()
                    return event
                }
            }
        }
        .onDisappear {
            if let monitor = mouseUpMonitor {
                NSEvent.removeMonitor(monitor)
                mouseUpMonitor = nil
            }
            UiFreeze.shared.end()
        }
        .sheet(item: $queue.torrentSelection) { state in
            TorrentFilePickerSheet(
                files: state.files,
                title: state.itemName,
                onDone: { queue.confirmTorrentSelection(indexes: $0) },
                onCancel: { queue.cancelTorrentSelection() }
            )
        }
        .sheet(item: $queue.linkRefreshTarget) { item in
            LinkRefreshSheet(
                item: item,
                onDone: { queue.refreshLink(item, newURL: $0) },
                onCancel: { queue.cancelLinkRefresh() }
            )
        }
    }

    // MARK: - Potongan body (dipisah agar type-checker tidak timeout)

    @ViewBuilder
    private var engineBanner: some View {
        if let engineError = queue.engineError {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                Text(engineError).font(.caption).lineLimit(2)
                Spacer(minLength: 4)
                Button(NSLocalizedString("common.retry", value: "Coba Lagi", comment: "")) {
                    queue.retryEngineNow()
                }
                .font(.caption).noFocusRing()
            }
            .padding(10)
            .glassCard(radius: 12, tint: .orange, showStroke: false)
            .padding(.horizontal, 16)
        }
    }

    private func header(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(vm.selectionMode ? vm.selectionSubtitle() : vm.title())
                        .font(gettoFont(20, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .allowsTightening(true)
                    Text(listSubtitle(count: count))
                        .font(gettoFont(11))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .layoutPriority(1)

                Spacer(minLength: 6)

                if vm.selectionMode {
                    selectionDoneButton
                        .padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.gettoSurface))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.gettoHairline, lineWidth: 1)
                        )
                } else {
                    // Biarkan layout yang memutuskan: kontrol lengkap dipakai
                    // selama masih muat, sehingga semua menu tetap terlihat.
                    // Baru jatuh ke versi ringkas bila judul + tombol sempit.
                    ViewThatFits(in: .horizontal) {
                        headerControls
                        compactHeaderControls
                    }
                }
            }

            searchField
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .frame(maxWidth: contentMaxWidth)
        .frame(maxWidth: .infinity)
    }

    private var headerControls: some View {
        HStack(spacing: 4) {
            SortMenuButton(vm: vm)
            filterButton
            ForEach(DownloadLayout.allCases, id: \.self) { layout in
                layoutButton(layout)
            }
            selectModeButton
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.gettoSurface))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.gettoHairline, lineWidth: 1)
        )
    }

    private var compactHeaderControls: some View {
        HStack(spacing: 4) {
            SortMenuButton(vm: vm)
            filterButton
            overflowMenu
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.gettoSurface))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.gettoHairline, lineWidth: 1)
        )
    }

    private var overflowMenu: some View {
        Menu {
            ForEach(DownloadLayout.allCases, id: \.self) { layout in
                Button {
                    vm.layout = layout
                } label: {
                    Label(layoutHelp(layout), systemImage: layout.icon)
                }
            }
            Divider()
            Button {
                vm.enterSelectionMode()
            } label: {
                Label(NSLocalizedString("select.enter", value: "Pilih unduhan", comment: ""),
                      systemImage: "checklist")
            }
            .disabled(vm.selection == .history || queue.items.isEmpty)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(gettoFont(13, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 36, height: 30)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .noFocusRing()
        .help(NSLocalizedString("toolbar.more", value: "Aksi unduhan", comment: ""))
        .accessibilityLabel(NSLocalizedString("toolbar.more", value: "Aksi unduhan", comment: ""))
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(gettoFont(12, weight: .medium))
                .foregroundColor(.secondary)
                .accessibilityHidden(true)

            TextField(NSLocalizedString("search.placeholder", value: "Cari atau tempel link…", comment: ""),
                      text: $vm.searchText)
                .textFieldStyle(.plain)
                .font(gettoFont(12))
                .focused($searchFocused)
                .onSubmit { searchFocused = false }
                .accessibilityLabel(NSLocalizedString("search.placeholder", value: "Cari atau tempel link…", comment: ""))

            if !vm.searchText.isEmpty {
                Button {
                    vm.searchText = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(gettoFont(11.5))
                        .foregroundColor(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .help(NSLocalizedString("search.clear", value: "Hapus pencarian", comment: ""))
                .accessibilityLabel(NSLocalizedString("search.clear", value: "Hapus pencarian", comment: ""))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.gettoSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    searchFocused ? Color.gettoAccent.opacity(0.6) : Color.gettoHairline,
                    lineWidth: 1
                )
        )
        .contentShape(Rectangle())
        .onTapGesture { searchFocused = true }
        .onExitCommand {
            if !vm.searchText.isEmpty { vm.searchText = "" }
            else { searchFocused = false }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: searchFocused)
    }

    @ViewBuilder
    private func content(models: [DownloadRowModel]) -> some View {
        if models.isEmpty {
            emptyState
        } else if vm.layout == .grid {
            gridContent(models)
        } else if vm.layout == .table {
            compactTable(models)
                .frame(maxWidth: contentMaxWidth)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity)
        } else {
            listContent(models)
        }
    }

    private func gridContent(_ models: [DownloadRowModel]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 360), spacing: 12)],
                      spacing: 12) {
                ForEach(models) { model in
                    DownloadTile(
                        model: model,
                        selected: selectedId == model.id,
                        selectionMode: vm.selectionMode,
                        checked: vm.isCheckedId(model.id),
                        onAccessibilitySelect: { handleAccessibilitySelect(model) },
                        onRequestDelete: { requestDelete($0) }
                    )
                    .onTapGesture { handleTap(model) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { openDetail(model) })
                    .onDrag {
                        // Hentikan update UI antrean selama drag, TANPA mengubah
                        // state SwiftUI: tidak ada render ulang di lift-off.
                        UiFreeze.shared.begin()
                        return NSItemProvider(object: model.id.uuidString as NSString)
                    } preview: {
                        // Pratinjau ringan: warna solid, bukan material kaca.
                        // Render material pertama kali memakan waktu dan
                        // membuat tarikan pertama tersendat.
                        HStack(spacing: 8) {
                            Image(systemName: iconForFile(model.name))
                                .foregroundColor(.accentColor)
                            Text(model.name)
                                .font(.callout)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(nsColor: .controlBackgroundColor),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                    }
                    .onDrop(of: [.text], isTargeted: nil) { providers in
                        dropRow(providers, into: model.id)
                    }
                }
            }
            .frame(maxWidth: contentMaxWidth)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }

    private func listContent(_ models: [DownloadRowModel]) -> some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(models) { model in
                    DownloadCard(
                        model: model,
                        selected: selectedId == model.id,
                        selectionMode: vm.selectionMode,
                        checked: vm.isCheckedId(model.id),
                        onAccessibilitySelect: { handleAccessibilitySelect(model) },
                        onRequestDelete: { requestDelete($0) }
                    )
                    .equatable()
                    .onTapGesture { handleTap(model) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { openDetail(model) })
                    .onDrag {
                        // Hentikan update UI antrean selama drag, TANPA mengubah
                        // state SwiftUI: tidak ada render ulang di lift-off.
                        UiFreeze.shared.begin()
                        return NSItemProvider(object: model.id.uuidString as NSString)
                    } preview: {
                        // Pratinjau ringan: warna solid, bukan material kaca.
                        // Render material pertama kali memakan waktu dan
                        // membuat tarikan pertama tersendat.
                        HStack(spacing: 8) {
                            Image(systemName: iconForFile(model.name))
                                .foregroundColor(.accentColor)
                            Text(model.name)
                                .font(.callout)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(nsColor: .controlBackgroundColor),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                    }
                    .onDrop(of: [.text], isTargeted: nil) { providers in
                        dropRow(providers, into: model.id)
                    }
                }
            }
            .frame(maxWidth: contentMaxWidth)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }

    private func dropRow(_ providers: [NSItemProvider], into targetID: UUID) -> Bool {
        UiFreeze.shared.end()
        guard let provider = providers.first else { return false }
        // Bungkus bound method MainActor agar tidak ditangkap langsung oleh
        // closure @Sendable milik NSItemProvider.
        let move = UncheckedBox(actions.move)
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let id = object as? String, let dragged = UUID(uuidString: id) else { return }
            DispatchQueue.main.async { move.value(dragged, targetID) }
        }
        return true
    }

    @ViewBuilder
    private func bottomAreas(source: [DownloadItem]) -> some View {
        // Baris aksi sebagai elemen layout (bukan overlay) agar tidak
        // menutup klik kartu di bawahnya.
        if !vm.selectedIds.isEmpty && (vm.selectionMode || vm.layout == .table) && !source.isEmpty {
            selectionBar
                .frame(maxWidth: contentMaxWidth)
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
                .padding(.top, 6)
                .frame(maxWidth: .infinity)
        }
        if showUndoToast {
            undoToast
                .frame(maxWidth: contentMaxWidth)
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity)
                .task(id: undoToken) {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        showUndoToast = false
                        undoSnapshot = []
                        undoHistoryIDs = []
                        // Lepas closure snapshot agar tidak tertahan selamanya.
                        DeleteUndoCoordinator.shared.clear()
                    }
                }
        }
    }

    // MARK: - Satu jalur penghapusan untuk kartu/tile/menu/massal

    private func requestDelete(_ model: DownloadRowModel) {
        guard let item = actions.resolved(model.id) else { return }
        pendingDelete = [item]
        showBulkDelete = true
    }

    /// Snapshot diambil SEBELUM penghapusan. `DownloadItem` adalah struct,
    /// jadi status/progres/jadwal/header tetap utuh untuk undo. Keanggotaan
    /// Riwayat juga disimpan (bug lama: undo selalu memulihkan `items` saja).
    private func removeItems(_ targets: [DownloadItem], deleteFiles: Bool) {
        guard !targets.isEmpty else { return }
        let toHistory = vm.selection == .history
        let historyIDs = Set(queue.history.filter { item in targets.contains { $0.id == item.id } }.map(\.id))
        if deleteFiles {
            // Berkas masuk Sampah -> sengaja TIDAK ada undo.
            if toHistory { queue.removeFromHistory(targets, deleteFiles: true) }
            else { queue.cancel(targets, deleteFiles: true) }
            discardUndo()
        } else {
            if toHistory { queue.removeFromHistory(targets) }
            else { queue.cancel(targets, deleteFiles: false) }
            showUndo(snapshot: targets, historyIDs: historyIDs, toHistory: toHistory)
        }
        afterBulkDelete()
    }

    private func afterBulkDelete() {
        pendingDelete = []
        vm.exitSelectionMode()
        selectedId = nil
    }

    // MARK: - Undo helper

    private func showUndo(snapshot: [DownloadItem], historyIDs: Set<UUID>, toHistory: Bool) {
        guard !snapshot.isEmpty else { return }
        undoSnapshot = snapshot
        undoHistoryIDs = historyIDs
        undoToHistory = toHistory
        undoToken += 1
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showUndoToast = true }

        let q = queue
        DeleteUndoCoordinator.shared.register(undoManager: undoManager) {
            DeleteUndoCoordinator.restore(snapshot: snapshot,
                                          historyIDs: historyIDs,
                                          toHistory: toHistory,
                                          queue: q)
        }
    }

    private func discardUndo() {
        undoToken += 1
        showUndoToast = false
        undoSnapshot = []
        undoHistoryIDs = []
        DeleteUndoCoordinator.shared.clear()
    }

    private func performUndo() {
        guard !undoSnapshot.isEmpty else { return }
        DeleteUndoCoordinator.restore(snapshot: undoSnapshot,
                                      historyIDs: undoHistoryIDs,
                                      toHistory: undoToHistory,
                                      queue: queue)
        discardUndo()
        selectedId = nil
    }

    // MARK: - Aksi ketuk

    private func handleTap(_ model: DownloadRowModel) {
        if vm.selectionMode {
            vm.toggleCheckId(model.id)
        } else {
            select(model)
        }
    }

    private func handleAccessibilitySelect(_ model: DownloadRowModel) {
        if vm.selectionMode {
            vm.toggleCheckId(model.id)
        } else {
            select(model)
        }
    }

    private func select(_ model: DownloadRowModel) {
        selectedId = model.id
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    /// Klik ganda membuka halaman detail (sebelumnya hanya lewat menu konteks).
    private func openDetail(_ model: DownloadRowModel) {
        guard !vm.selectionMode else { return }
        selectedId = model.id
        NotificationCenter.default.post(name: .gettoShowInfo, object: model.id)
    }

    // MARK: - Tabel kompak (sortable + multi-select)

    @ViewBuilder
    private func compactTable(_ models: [DownloadRowModel]) -> some View {
        Table(models, selection: $vm.selectedIds, sortOrder: $tableSort) {
            TableColumn(NSLocalizedString("detail.fileName", value: "Nama file", comment: ""), value: \.name) { model in
                HStack(spacing: 8) {
                    FileTile(fileName: model.name, size: 24)
                    Text(model.name).lineLimit(1).truncationMode(.middle)
                    if model.isScheduled {
                        Image(systemName: "calendar").foregroundColor(.secondary)
                            .help(NSLocalizedString("badge.scheduled", value: "Dijadwalkan", comment: ""))
                    }
                    if model.isLimited {
                        Image(systemName: "gauge.with.needle").foregroundColor(.secondary)
                            .help(NSLocalizedString("badge.limited", value: "Ada batas kecepatan", comment: ""))
                    }
                    if model.hasChecksum {
                        Image(systemName: "checksum").foregroundColor(.secondary)
                            .help(NSLocalizedString("badge.checksum", value: "Ada checksum", comment: ""))
                    }
                }
            }
            .width(260)
            TableColumn(NSLocalizedString("detail.status", value: "Status", comment: ""), value: \.statusText)
            TableColumn(NSLocalizedString("detail.size", value: "Ukuran", comment: ""), value: \.totalBytes) {
                Text(formatBytes($0.totalBytes))
            }
            TableColumn(NSLocalizedString("detail.progress", value: "Progres", comment: ""), value: \.progress) {
                Text(String(format: "%.0f%%", $0.progress * 100))
            }
            TableColumn(NSLocalizedString("detail.speed", value: "Kecepatan", comment: ""), value: \.speed) {
                Text(formatSpeed($0.speed))
            }
            TableColumn("ETA", value: \.eta) { Text(formatETA($0.eta)) }
        }
        .frame(minHeight: 260)
    }

    // MARK: - Filter lanjutan

    private var filterButton: some View {
        Button { showFilter.toggle() } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(gettoFont(12, weight: .medium))
                .foregroundColor(vm.hasAdvancedFilters ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(vm.hasAdvancedFilters ? Color.gettoRaised : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .popover(isPresented: $showFilter, arrowEdge: .top) {
            AdvancedFilterPanel(vm: vm)
        }
        .help(NSLocalizedString("filter.title", value: "Filter lanjutan", comment: ""))
        .accessibilityLabel(NSLocalizedString("filter.title", value: "Filter lanjutan", comment: ""))
    }

    private var activeFilterSummary: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .foregroundColor(.secondary).font(.caption)
            Text(NSLocalizedString("filter.active", value: "Filter lanjutan aktif", comment: ""))
                .font(.caption).foregroundColor(.secondary)
            Spacer()
            Button(NSLocalizedString("filter.reset", value: "Kosongkan filter", comment: "")) {
                vm.resetAdvancedFilters()
            }
            .font(.caption).noFocusRing()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.gettoRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.gettoHairline, lineWidth: 1)
        )
    }

    // MARK: - Mode pilih

    private var selectModeButton: some View {
        Button { vm.enterSelectionMode() } label: {
            Image(systemName: "checklist")
                .font(gettoFont(12, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .disabled(vm.selection == .history || queue.items.isEmpty)
        .opacity(queue.items.isEmpty ? 0.4 : 1)
        .help(NSLocalizedString("select.enter", value: "Pilih unduhan", comment: ""))
    }

    private var selectionDoneButton: some View {
        Button { vm.exitSelectionMode() } label: {
            Text(NSLocalizedString("select.done", value: "Selesai", comment: ""))
                .font(gettoFont(12, weight: .medium))
                .foregroundColor(.primary)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .help(NSLocalizedString("select.done", value: "Selesai", comment: ""))
    }

    private var selectionBar: some View {
        let shown = vm.selection == .history ? queue.history : queue.items
        let list = vm.filteredAdvanced(shown)
        let checked = vm.checkedItems(from: shown)
        let allOn = vm.allChecked(in: list)
        return HStack(spacing: 10) {
            Button {
                vm.setAllChecked(!allOn, in: list)
            } label: {
                Text(allOn
                     ? NSLocalizedString("select.none", value: "Batal Pilih", comment: "")
                     : NSLocalizedString("select.all", value: "Pilih Semua", comment: ""))
                    .font(gettoFont(12, weight: .medium))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .noFocusRing()

            Text(checkedCountText(checked.count))
                .font(gettoFont(11))
                .monospacedDigit()
                .foregroundColor(.secondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Menu {
                batchMenuContent(checked)
            } label: {
                Image(systemName: "ellipsis")
                    .font(gettoFont(13, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .noFocusRing()
            .disabled(checked.isEmpty)
            .opacity(checked.isEmpty ? 0.4 : 1)
            .help(NSLocalizedString("batch.title", value: "Aksi Massal", comment: ""))
            .accessibilityLabel(NSLocalizedString("batch.title", value: "Aksi Massal", comment: ""))

            Button {
                if !checked.isEmpty {
                    pendingDelete = checked
                    showBulkDelete = true
                }
            } label: {
                Image(systemName: "trash")
                    .font(gettoFont(12.5, weight: .medium))
                    .foregroundColor(Color.gettoNegative)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .noFocusRing()
            .disabled(checked.isEmpty)
            .opacity(checked.isEmpty ? 0.4 : 1)
            .help(NSLocalizedString("delete.action.files", value: "Hapus File", comment: ""))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.gettoSurface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.gettoHairline, lineWidth: 1))
    }

    private func checkedCountText(_ count: Int) -> String {
        String(format: NSLocalizedString("select.count", value: "%d dipilih", comment: ""), count)
    }

    @ViewBuilder
    private func batchMenuContent(_ checked: [DownloadItem]) -> some View {
        Button {
            applyBatch { checked.forEach { queue.pause($0) } }
        } label: {
            Label(NSLocalizedString("batch.pause", value: "Jeda", comment: ""), systemImage: "pause.fill")
        }
        Button {
            applyBatch { checked.forEach { queue.resume($0) } }
        } label: {
            Label(NSLocalizedString("batch.resume", value: "Lanjutkan", comment: ""), systemImage: "play.fill")
        }
        Button {
            applyBatch { checked.forEach { queue.retry($0) } }
        } label: {
            Label(NSLocalizedString("batch.retry", value: "Unduh Ulang", comment: ""), systemImage: "arrow.clockwise")
        }
        Divider()
        Menu {
            Button { applyBatch { queue.setPriority(checked, priority: 0) } } label: {
                Text(NSLocalizedString("priority.high", value: "Tinggi", comment: ""))
            }
            Button { applyBatch { queue.setPriority(checked, priority: 1) } } label: {
                Text(NSLocalizedString("priority.normal", value: "Normal", comment: ""))
            }
            Button { applyBatch { queue.setPriority(checked, priority: 2) } } label: {
                Text(NSLocalizedString("priority.low", value: "Rendah", comment: ""))
            }
        } label: {
            Label(NSLocalizedString("batch.priority", value: "Ubah Prioritas", comment: ""), systemImage: "flame")
        }
        Menu {
            Button { applyBatch { queue.schedule(checked, at: tomorrowMorning()) } } label: {
                Text(NSLocalizedString("batch.tomorrow", value: "Mulai Besok", comment: ""))
            }
            Button { applyBatch { queue.schedule(checked, at: nil) } } label: {
                Text(NSLocalizedString("batch.noSchedule", value: "Tanpa Jadwal", comment: ""))
            }
        } label: {
            Label(NSLocalizedString("batch.schedule", value: "Jadwalkan", comment: ""), systemImage: "calendar")
        }
        Divider()
        Button { vm.exitSelectionMode() } label: {
            Label(NSLocalizedString("batch.deselect", value: "Batalkan Pilihan", comment: ""), systemImage: "xmark.circle")
        }
    }

    private func applyBatch(_ action: () -> Void) {
        action()
        vm.exitSelectionMode()
    }

    private func tomorrowMorning() -> Date {
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.day = (comps.day ?? 1) + 1
        comps.hour = 9
        comps.minute = 0
        comps.second = 0
        return Calendar.current.date(from: comps) ?? Date().addingTimeInterval(86_400)
    }

    private func layoutButton(_ layout: DownloadLayout) -> some View {
        let active = vm.layout == layout
        return Button { vm.layout = layout } label: {
            Image(systemName: layout.icon)
                .font(gettoFont(12, weight: .medium))
                .foregroundColor(active ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Color.gettoRaised : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .help(layoutHelp(layout))
    }

    private func layoutHelp(_ layout: DownloadLayout) -> String {
        switch layout {
        case .list: return NSLocalizedString("layout.list", value: "Tampilan daftar", comment: "")
        case .grid: return NSLocalizedString("layout.grid", value: "Tampilan grid", comment: "")
        case .table: return NSLocalizedString("layout.table", value: "Tampilan tabel kompak", comment: "")
        }
    }

    private func listSubtitle(count: Int) -> String {
        let active = queue.items.filter { $0.status == .downloading }.count
        if active > 0 {
            return String(format: NSLocalizedString("list.subtitle.active", value: "%d item • %d sedang berjalan", comment: ""),
                          count, active)
        }
        return String(format: NSLocalizedString("list.subtitle.count", value: "%d item", comment: ""), count)
    }

    // MARK: - Toast Undo

    private var undoToast: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward")
                .font(gettoFont(12, weight: .medium))
                .foregroundColor(Color.gettoAccent)
                .accessibilityHidden(true)
            Text(NSLocalizedString("undo.message", value: "Unduhan dihapus dari daftar.", comment: ""))
                .font(gettoFont(12))
                .foregroundColor(.primary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Button { performUndo() } label: {
                Text(NSLocalizedString("undo.action", value: "Urungkan", comment: ""))
                    .font(gettoFont(12, weight: .medium))
                    .foregroundColor(Color.gettoAccent)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .noFocusRing()
            .frame(minWidth: 28)
            .accessibilityLabel(NSLocalizedString("undo.action", value: "Urungkan", comment: ""))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.gettoSurface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.gettoHairline, lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
    }

    // MARK: - Empty state kontekstual

    private var isSearching: Bool {
        !vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var emptyStateMessage: String {
        if isSearching {
            return NSLocalizedString("list.empty.search", value: "Tidak ada hasil pencarian.", comment: "")
        }
        switch vm.selection {
        case .history: return NSLocalizedString("list.empty.history", value: "Riwayat masih kosong.", comment: "")
        case .failed: return NSLocalizedString("list.empty.failed", value: "Tidak ada unduhan yang gagal.", comment: "")
        case .active: return NSLocalizedString("list.empty.active", value: "Tidak ada unduhan yang sedang berjalan.", comment: "")
        case .queued: return NSLocalizedString("list.empty.queued", value: "Tidak ada unduhan dalam antrean.", comment: "")
        case .completed: return NSLocalizedString("list.empty.completed", value: "Belum ada unduhan yang selesai.", comment: "")
        default: return NSLocalizedString("list.empty", value: "Belum ada unduhan. Tekan + atau ⌘N untuk menambah.", comment: "")
        }
    }

    private var emptyStateIcon: String {
        if isSearching { return "magnifyingglass" }
        switch vm.selection {
        case .history: return "clock.arrow.circlepath"
        case .failed: return "xmark.circle"
        case .completed: return "checkmark.circle"
        case .active, .queued: return "clock"
        default: return "arrow.down.circle"
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 20)
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.gettoSurface)
                    .frame(width: 64, height: 64)
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.gettoHairline, lineWidth: 1)
                    .frame(width: 64, height: 64)
                Image(systemName: emptyStateIcon)
                    .font(gettoFont(24, weight: .regular))
                    .foregroundColor(.secondary)
            }
            .accessibilityHidden(true)

            Text(emptyStateMessage)
                .font(gettoFont(13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 320)

            if !isSearching {
                Button {
                    NotificationCenter.default.post(name: .gettoOpenAddSheet, object: nil)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(gettoFont(10.5, weight: .semibold))
                            .foregroundColor(Color.gettoAccent)
                        Text(NSLocalizedString("menu.add", value: "Tambah Unduhan…", comment: ""))
                            .font(gettoFont(12, weight: .medium))
                            .foregroundColor(.primary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.gettoRaised))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.gettoHairline, lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .padding(.top, 2)
                .help(NSLocalizedString("menu.add", value: "Tambah Unduhan…", comment: ""))
            }
            Spacer(minLength: 20)
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Panel filter lanjutan

struct AdvancedFilterPanel: View {
    @ObservedObject var vm: DownloadListViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(NSLocalizedString("filter.title", value: "Filter lanjutan", comment: ""))
                .font(.headline)
            HStack {
                Text(NSLocalizedString("filter.site", value: "Situs", comment: ""))
                    .frame(width: 70, alignment: .leading)
                TextField(NSLocalizedString("filter.siteHint", value: "cth. youtube", comment: ""), text: $vm.filterSite)
                    .textFieldStyle(.roundedBorder)
            }
            HStack {
                Text(NSLocalizedString("filter.from", value: "Dari", comment: ""))
                    .frame(width: 70, alignment: .leading)
                DatePicker("", selection: Binding(
                    get: { vm.filterFromDate ?? Date(timeIntervalSince1970: 0) },
                    set: { vm.filterFromDate = $0 }), displayedComponents: .date)
                    .labelsHidden()
                Toggle(NSLocalizedString("filter.any", value: "Semua", comment: ""), isOn: Binding(
                    get: { vm.filterFromDate == nil },
                    set: { vm.filterFromDate = $0 ? nil : Date() }))
                    .labelsHidden()
            }
            HStack {
                Text(NSLocalizedString("filter.to", value: "Sampai", comment: ""))
                    .frame(width: 70, alignment: .leading)
                DatePicker("", selection: Binding(
                    get: { vm.filterToDate ?? Date() },
                    set: { vm.filterToDate = $0 }), displayedComponents: .date)
                    .labelsHidden()
                Toggle(NSLocalizedString("filter.any", value: "Semua", comment: ""), isOn: Binding(
                    get: { vm.filterToDate == nil },
                    set: { vm.filterToDate = $0 ? nil : Date() }))
                    .labelsHidden()
            }
            HStack {
                Text(NSLocalizedString("filter.size", value: "Ukuran (MB)", comment: ""))
                    .frame(width: 70, alignment: .leading)
                TextField("0", value: Binding(
                    get: { vm.filterMinSize / 1_048_576 },
                    set: { vm.filterMinSize = max(0, $0) * 1_048_576 }), formatter: NumberFormatter())
                    .frame(width: 70)
                Text("—")
                TextField("0", value: Binding(
                    get: { vm.filterMaxSize / 1_048_576 },
                    set: { vm.filterMaxSize = $0 > 0 ? max(0, $0) * 1_048_576 : 0 }), formatter: NumberFormatter())
                    .frame(width: 70)
            }
            HStack {
                Spacer()
                Button(NSLocalizedString("filter.reset", value: "Kosongkan filter", comment: "")) {
                    vm.resetAdvancedFilters()
                }
                .noFocusRing()
            }
        }
        .font(.callout)
        .padding(14)
        .frame(minWidth: 300)
    }
}

// MARK: - Tombol sortir (popover, bukan Menu)

struct SortMenuButton: View {
    @ObservedObject var vm: DownloadListViewModel
    @State private var showMenu = false

    var body: some View {
        Button { showMenu.toggle() } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(gettoFont(12, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .popover(isPresented: $showMenu, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(NSLocalizedString("sort.title", value: "Urutkan", comment: ""))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                ForEach(SortOrder.allCases, id: \.self) { o in
                    Button {
                        vm.sortOrder = o
                        showMenu = false
                    } label: {
                        HStack {
                            Text(o.label).font(.body).foregroundColor(.primary)
                            Spacer()
                            if vm.sortOrder == o {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.blue)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .noFocusRing()
                    .accessibilityLabel(o.label)
                }
            }
            .padding(8)
            .frame(minWidth: 200)
        }
        .help(NSLocalizedString("sort.title", value: "Urutkan", comment: ""))
        .accessibilityLabel(NSLocalizedString("sort.title", value: "Urutkan", comment: ""))
    }
}

// MARK: - Kartu baris unduhan (Equatable: hanya model yang berubah yang gambar ulang)

struct DownloadCard: View, Equatable {
    let model: DownloadRowModel
    var selected: Bool
    var selectionMode: Bool = false
    var checked: Bool = false
    let actions: DownloadRowActions = .shared
    var onAccessibilitySelect: () -> Void
    var onRequestDelete: (DownloadRowModel) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var compactType = false

    private var highlighted: Bool { selectionMode ? checked : selected }

    static func == (lhs: DownloadCard, rhs: DownloadCard) -> Bool {
        lhs.model == rhs.model && lhs.selected == rhs.selected
            && lhs.selectionMode == rhs.selectionMode && lhs.checked == rhs.checked
            && lhs.actions === rhs.actions
    }

    var body: some View {
        HStack(spacing: 12) {
            if selectionMode { checkmark }
            thumb
            VStack(alignment: .leading, spacing: 4) {
                Text(model.name)
                    .font(gettoFont(13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if model.status == .downloading {
                    HStack(spacing: 8) {
                        CapsuleProgressBar(progress: model.progress, height: 4)
                        Text("\(Int(model.progress * 100))%")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .frame(width: 32, alignment: .trailing)
                    }
                }
                Text(model.subtitleLine)
                    .font(gettoFont(11))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .lineLimit(model.status == .failed ? 2 : 1)
                badgeRow
            }
            Spacer(minLength: 6)
            if !selectionMode { trailing }
        }
        .padding(12)
        .glassCard(tint: highlighted ? Color.gettoAccent : nil, showStroke: highlighted)
        .optionalContextMenu(enabled: !selectionMode) {
            DownloadContextMenuItems(model: model, onRequestDelete: onRequestDelete)
        }
        .modifier(CardAccessibility(model: model, actions: actions,
                                    selectionMode: selectionMode, highlighted: highlighted,
                                    onAccessibilitySelect: onAccessibilitySelect))
        // Dynamic Type: baris padat memakai font semantik + truncation.
        .dynamicTypeSize(compactType ? DynamicTypeSize.xSmall...DynamicTypeSize.large : DynamicTypeSize.xSmall...DynamicTypeSize.accessibility3)
        .onChange(of: dynamicTypeSize) { newSize in compactType = newSize >= .xxLarge }
    }

    private var badgeRow: some View {
        let flags: [(String, String)] = {
            var out: [(String, String)] = []
            if model.isScheduled {
                out.append(("calendar", NSLocalizedString("badge.scheduled", value: "Dijadwalkan", comment: "")))
            }
            if model.isLimited {
                out.append(("gauge.with.needle", NSLocalizedString("badge.limited", value: "Ada batas kecepatan", comment: "")))
            }
            if model.hasChecksum {
                out.append(("checksum", NSLocalizedString("badge.checksum", value: "Ada checksum", comment: "")))
            }
            return out
        }()
        return Group {
            if !flags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(flags, id: \.1) { icon, label in
                        Image(systemName: icon)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(.secondary)
                            .help(label)
                            .accessibilityLabel(label)
                    }
                }
            }
        }
    }

    private struct CardAccessibility: ViewModifier {
        let model: DownloadRowModel
        let actions: DownloadRowActions
        let selectionMode: Bool
        let highlighted: Bool
        let onAccessibilitySelect: () -> Void

        func body(content: Content) -> some View {
            let base = content
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(model.name), \(model.subtitleLine)")
                .accessibilityAddTraits(highlighted ? .isSelected : [])
                .accessibilityAction(named: NSLocalizedString("a11y.openDetail", value: "Buka detail", comment: "")) {
                    onAccessibilitySelect()
                }
            if selectionMode { return AnyView(base) }
            switch model.status {
            case .downloading, .queued, .seeding:
                return AnyView(base.accessibilityAction(named: NSLocalizedString("menu.pause", value: "Pause", comment: "")) {
                    actions.pause(model.id)
                })
            case .paused, .failed:
                return AnyView(base.accessibilityAction(named: NSLocalizedString("menu.resume", value: "Resume", comment: "")) {
                    actions.resume(model.id)
                })
            case .completed:
                return AnyView(base)
            }
        }
    }

    private var checkmark: some View {
        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
            .font(gettoFont(16, weight: .regular))
            .foregroundColor(checked ? Color.gettoAccent : Color.secondary)
    }

    @ViewBuilder
    private var thumb: some View {
        if ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains(model.ext),
           model.status == .completed {
            // AsyncImage memakai URLSession dan tidak bisa membaca file://,
            // jadi thumbnail gambar lokal dulu tidak pernah muncul. NSImage
            // membaca langsung dari disk.
            if let image = NSImage(contentsOfFile: model.destinationPath) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                FileTile(fileName: model.name)
            }
        } else {
            FileTile(fileName: model.name)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        HStack(spacing: 6) {
            switch model.status {
            case .downloading, .queued, .seeding:
                Button { actions.pause(model.id) } label: {
                    Image(systemName: "pause.fill")
                        .font(gettoFont(11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.gettoRaised))
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .help(NSLocalizedString("menu.pause", value: "Pause", comment: ""))
                .accessibilityLabel(NSLocalizedString("menu.pause", value: "Pause", comment: ""))
                .accessibilityHint(NSLocalizedString("a11y.pauseHint", value: "Jeda unduhan ini", comment: ""))
            case .paused, .failed:
                Button { actions.resume(model.id) } label: {
                    Image(systemName: "play.fill")
                        .font(gettoFont(11, weight: .semibold))
                        .foregroundColor(Color.gettoAccent)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.gettoRaised))
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .help(NSLocalizedString("menu.resume", value: "Resume", comment: ""))
                .accessibilityLabel(NSLocalizedString("menu.resume", value: "Resume", comment: ""))
                .accessibilityHint(NSLocalizedString("a11y.resumeHint", value: "Lanjutkan unduhan ini", comment: ""))
            case .completed:
                Image(systemName: "checkmark.circle")
                    .font(gettoFont(16))
                    .foregroundColor(.secondary)
            }
            CardMenuButton(model: model, onRequestDelete: onRequestDelete)
        }
    }
}

// MARK: - Tombol "..." popover (pengganti Menu yang flaky di macOS 13)

struct CardMenuButton: View, Equatable {
    let model: DownloadRowModel
    let actions: DownloadRowActions = .shared
    var onRequestDelete: (DownloadRowModel) -> Void
    @State private var showMenu = false

    static func == (lhs: CardMenuButton, rhs: CardMenuButton) -> Bool {
        lhs.model == rhs.model && lhs.actions === rhs.actions
    }

    var body: some View {
        Button { showMenu.toggle() } label: {
            Image(systemName: "ellipsis")
                .font(gettoFont(13, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .popover(isPresented: $showMenu, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 2) { menuRows }
                .padding(8)
                .frame(minWidth: 200)
        }
        .accessibilityLabel(NSLocalizedString("menu.more", value: "Menu", comment: "Tombol opsi tambahan baris unduhan"))
        .accessibilityHint(NSLocalizedString("a11y.moreHint", value: "Buka menu unduhan", comment: ""))
    }

    private func dismissThen(_ action: @escaping () -> Void) {
        showMenu = false
        action()
    }

    @ViewBuilder
    private var menuRows: some View {
        menuRow("info.circle", NSLocalizedString("menu.info", value: "Info File", comment: "")) {
            dismissThen {
                NotificationCenter.default.post(name: .gettoShowInfo, object: model.id)
            }
        }
        if model.status == .downloading || model.status == .queued {
            menuRow("pause.fill", NSLocalizedString("menu.pause", value: "Pause", comment: "")) {
                dismissThen { actions.pause(model.id) }
            }
        }
        if model.status == .paused || model.status == .failed {
            menuRow("play.fill", NSLocalizedString("menu.resume", value: "Resume", comment: "")) {
                dismissThen { actions.resume(model.id) }
            }
            menuRow("arrow.clockwise", NSLocalizedString("menu.retry", value: "Unduh Ulang", comment: "")) {
                dismissThen { actions.retry(model.id) }
            }
        }
        if model.kind != .torrent, model.status == .failed || model.status == .paused {
            menuRow("arrow.triangle.2.circlepath", NSLocalizedString("menu.refreshLink", value: "Perbarui Link…", comment: "")) {
                dismissThen { actions.refreshLink(model.id) }
            }
        }
        menuRow("link", NSLocalizedString("menu.copyLink", value: "Salin Link", comment: "")) {
            dismissThen { actions.copyLink(model.id) }
        }
        if model.status == .queued || model.status == .paused || model.status == .downloading {
            Divider()
            menuRow("flame", NSLocalizedString("priority.high", value: "Tinggi", comment: "")) {
                dismissThen { actions.setPriority(model.id, priority: 0) }
            }
            menuRow("equal", NSLocalizedString("priority.normal", value: "Normal", comment: "")) {
                dismissThen { actions.setPriority(model.id, priority: 1) }
            }
            menuRow("arrow.down", NSLocalizedString("priority.low", value: "Rendah", comment: "")) {
                dismissThen { actions.setPriority(model.id, priority: 2) }
            }
        }
        if model.status == .completed {
            menuRow("eye", NSLocalizedString("menu.quickLook", value: "Quick Look", comment: "")) {
                dismissThen { actions.quickLook(model.id) }
            }
            menuRow("doc.on.doc", NSLocalizedString("menu.openFile", value: "Buka File", comment: "")) {
                dismissThen { actions.openFile(model.id) }
            }
            menuRow("magnifyingglass", NSLocalizedString("menu.showFinder", value: "Tampilkan di Finder", comment: "")) {
                dismissThen { actions.reveal(model.id) }
            }
        }
        Divider()
        menuRow("trash", NSLocalizedString("menu.delete", value: "Hapus", comment: ""), destructive: true) {
            dismissThen { onRequestDelete(model) }
        }
    }

    private func menuRow(_ icon: String, _ title: String, destructive: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.body)
                .foregroundColor(destructive ? .red : .primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .accessibilityLabel(title)
    }
}

// MARK: - Menu konteks bersama (mode daftar & grid & tabel)

struct DownloadContextMenuItems: View {
    let model: DownloadRowModel
    let actions: DownloadRowActions = .shared
    var onRequestDelete: (DownloadRowModel) -> Void

    var body: some View {
        Button(NSLocalizedString("menu.info", value: "Info File", comment: "")) {
            NotificationCenter.default.post(name: .gettoShowInfo, object: model.id)
        }
        if model.status == .downloading || model.status == .queued || model.status == .seeding {
            Button(NSLocalizedString("menu.pause", value: "Pause", comment: "")) { actions.pause(model.id) }
        }
        if model.status == .paused || model.status == .failed {
            Button(NSLocalizedString("menu.resume", value: "Resume", comment: "")) { actions.resume(model.id) }
            Button(NSLocalizedString("menu.retry", value: "Unduh Ulang", comment: "")) { actions.retry(model.id) }
        }
        if model.kind != .torrent, model.status == .failed || model.status == .paused {
            Button(NSLocalizedString("menu.refreshLink", value: "Perbarui Link…", comment: "")) { actions.refreshLink(model.id) }
        }
        Button(NSLocalizedString("menu.copyLink", value: "Salin Link", comment: "")) { actions.copyLink(model.id) }
        if model.status == .queued || model.status == .paused || model.status == .downloading {
            Divider()
            Button(NSLocalizedString("priority.high", value: "Tinggi", comment: "")) { actions.setPriority(model.id, priority: 0) }
            Button(NSLocalizedString("priority.normal", value: "Normal", comment: "")) { actions.setPriority(model.id, priority: 1) }
            Button(NSLocalizedString("priority.low", value: "Rendah", comment: "")) { actions.setPriority(model.id, priority: 2) }
        }
        if model.status == .completed {
            Button(NSLocalizedString("menu.quickLook", value: "Quick Look", comment: "")) { actions.quickLook(model.id) }
            Button(NSLocalizedString("menu.openFile", value: "Buka File", comment: "")) { actions.openFile(model.id) }
            Button(NSLocalizedString("menu.showFinder", value: "Tampilkan di Finder", comment: "")) { actions.reveal(model.id) }
        }
        Divider()
        Button(NSLocalizedString("menu.delete", value: "Hapus", comment: ""), role: .destructive) {
            onRequestDelete(model)
        }
    }
}

// MARK: - Tile grid kompak

struct DownloadTile: View, Equatable {
    let model: DownloadRowModel
    var selected: Bool
    var selectionMode: Bool = false
    var checked: Bool = false
    var onAccessibilitySelect: () -> Void
    var onRequestDelete: (DownloadRowModel) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var compactType = false

    private var highlighted: Bool { selectionMode ? checked : selected }

    static func == (lhs: DownloadTile, rhs: DownloadTile) -> Bool {
        lhs.model == rhs.model && lhs.selected == rhs.selected
            && lhs.selectionMode == rhs.selectionMode && lhs.checked == rhs.checked
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if selectionMode {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(gettoFont(16, weight: .regular))
                        .foregroundColor(checked ? Color.gettoAccent : Color.secondary)
                }
                FileTile(fileName: model.name, size: 36)
                Spacer()
                if !selectionMode {
                    if model.status == .completed {
                        Image(systemName: "checkmark.circle").foregroundColor(.secondary).font(gettoFont(16))
                    } else if model.status == .failed {
                        Image(systemName: "exclamationmark.circle").foregroundColor(Color.gettoNegative).font(gettoFont(16))
                    } else {
                        CardMenuButton(model: model, onRequestDelete: onRequestDelete)
                    }
                }
            }
            Text(model.name)
                .font(gettoFont(12, weight: .medium))
                .lineLimit(2)
                .truncationMode(.middle)
            if model.status == .downloading {
                CapsuleProgressBar(progress: model.progress, height: 4)
                Text("\(Int(model.progress * 100))% • \(formatSpeed(model.speed))")
                    .font(gettoFont(10))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            } else {
                Text(model.subtitleLine)
                    .font(gettoFont(11))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            badgeRow
        }
        .padding(12)
        .glassCard(tint: highlighted ? Color.gettoAccent : nil, showStroke: highlighted)
        .optionalContextMenu(enabled: !selectionMode) {
            DownloadContextMenuItems(model: model, onRequestDelete: onRequestDelete)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(model.name), \(model.subtitleLine)")
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .accessibilityAction(named: NSLocalizedString("a11y.openDetail", value: "Buka detail", comment: "")) {
            onAccessibilitySelect()
        }
        .accessibilityAction(named: NSLocalizedString("menu.pause", value: "Pause", comment: "")) {
            if model.status == .downloading || model.status == .queued || model.status == .seeding {
                DownloadRowActions.shared.pause(model.id)
            }
        }
        .accessibilityAction(named: NSLocalizedString("menu.resume", value: "Resume", comment: "")) {
            if model.status == .paused || model.status == .failed {
                DownloadRowActions.shared.resume(model.id)
            }
        }
        .dynamicTypeSize(compactType ? DynamicTypeSize.xSmall...DynamicTypeSize.large : DynamicTypeSize.xSmall...DynamicTypeSize.accessibility3)
        .onChange(of: dynamicTypeSize) { newSize in compactType = newSize >= .xxLarge }
    }

    private var badgeRow: some View {
        HStack(spacing: 6) {
            if model.isScheduled {
                Image(systemName: "calendar").font(.system(size: 9.5, weight: .medium)).foregroundColor(.secondary)
                    .accessibilityLabel(NSLocalizedString("badge.scheduled", value: "Dijadwalkan", comment: ""))
            }
            if model.isLimited {
                Image(systemName: "gauge.with.needle").font(.system(size: 9.5, weight: .medium)).foregroundColor(.secondary)
                    .accessibilityLabel(NSLocalizedString("badge.limited", value: "Ada batas kecepatan", comment: ""))
            }
            if model.hasChecksum {
                Image(systemName: "checksum").font(.system(size: 9.5, weight: .medium)).foregroundColor(.secondary)
                    .accessibilityLabel(NSLocalizedString("badge.checksum", value: "Ada checksum", comment: ""))
            }
        }
    }
}

// MARK: - Undo coordinator (dipindah ke file yang sudah ada di project)
/// Satu jalur undo untuk SEMUA penghapusan (kartu, tile, menu "…", menu
/// konteks, dan aksi massal). Coordinator ini dipakai sebagai target
/// `UndoManager`, sehingga ⌘Z / Edit → Undo memanggil jalur yang sama dengan
/// tombol "Urungkan" di toast.
///
/// Bug lama: `restoreDeleted(_, toHistory: false)` hanya mengembalikan `items`,
/// bukan keanggotaan `history`. Jadi unduhan yang selesai hilang permanen dari
/// Riwayat. Coordinator menyimpan *dua* snapshot saat penghapusan:
/// - `snapshot`: nilai item lengkap (struct), dan
/// - `historyIDs`: id yang saat itu memang ada di `history`.
/// Saat undo, keduanya dikembalikan lewat dua panggilan `restoreDeleted`.
final class DeleteUndoCoordinator: NSObject {
    static let shared = DeleteUndoCoordinator()

    private var restoreBlock: (() -> Void)?

    /// Daftarkan satu aksi undo. Toast fallback tetap ditampilkan oleh view.
    /// - Parameter undoManager: `@Environment(\.undoManager)` dari window;
    ///   bila nil, tombol toast yang jadi satu-satunya jalur undo.
    func register(undoManager: UndoManager?, restore: @escaping () -> Void) {
        restoreBlock = restore
        // JANGAN `removeAllActions()`: itu juga menghapus undo milik kolom
        // pencarian/TextField. Setiap penghapusan mendaftarkan action-nya
        // sendiri dengan closure yang ditangkap, jadi undo berurutan benar.
        undoManager?.registerUndo(withTarget: self) { target in
            target.performRestore(restore)
        }
    }

    func clear() {
        restoreBlock = nil
    }

    private func performRestore(_ restore: @escaping () -> Void) {
        restore()
    }

    /// Pulihkan item ke daftar DAN ke Riwayat sesuai keanggotaan awal.
    static func restore(snapshot: [DownloadItem],
                        historyIDs: Set<UUID>,
                        toHistory: Bool,
                        queue: QueueManager) {
        guard !snapshot.isEmpty else { return }
        // QueueManager terisolasi MainActor; jalankan pemulihan di aktor itu.
        Task { @MainActor in
            if toHistory {
                queue.restoreDeleted(snapshot, toHistory: true)
            } else {
                queue.restoreDeleted(snapshot, toHistory: false)
                let inHistory = snapshot.filter { historyIDs.contains($0.id) }
                if !inHistory.isEmpty { queue.restoreDeleted(inHistory, toHistory: true) }
            }
        }
    }
}

// MARK: - Row model & actions (dipindah ke file yang sudah ada di project)
/// Snapshot immutable untuk satu baris daftar/grid/tabel.
///
/// Row view tidak lagi mengamati seluruh `QueueManager` (@ObservedObject di
/// tiap kartu dulu membuat SEMUA baris gambar ulang 2×/detik). Model ini
/// dihasilkan sekali di level list; row view tinggal `Equatable` terhadap
/// modelnya, sehingga hanya baris yang benar-benar berubah yang di-render.
struct DownloadRowModel: Identifiable, Equatable {
    let id: UUID
    let name: String
    let urlString: String
    let destinationPath: String
    let status: DownloadStatus
    /// Versi lokal status untuk kolom tabel yang bisa diurutkan.
    let statusText: String
    let kind: DownloadKind
    let progress: Double
    let speed: Int64
    let eta: Int64
    let totalBytes: Int64
    let downloadedBytes: Int64
    let createdAt: Date
    let completedAt: Date?
    let errorMessage: String?
    let seeds: Int
    let peers: Int
    let uploadSpeed: Int64
    let ratio: Double
    let phaseDescription: String?
    let priority: Int
    let fileCategory: SidebarSelection
    let startAt: Date?
    let speedLimitKBps: Int
    let expectedChecksum: String?
    let mediaOptions: MediaOptions?
    let headerCount: Int

    init(_ item: DownloadItem) {
        id = item.id
        name = item.fileName
        urlString = item.urlString
        destinationPath = item.destinationPath
        status = item.status
        statusText = DownloadRowModel.localizedStatus(item.status)
        kind = item.kind
        progress = item.progress
        speed = item.speedBytesPerSec
        eta = item.etaSeconds
        totalBytes = item.totalBytes
        downloadedBytes = item.downloadedBytes
        createdAt = item.createdAt
        completedAt = item.completedAt
        errorMessage = item.errorMessage
        seeds = item.numSeeds
        peers = item.numPeers
        uploadSpeed = item.uploadSpeed
        ratio = item.ratio
        phaseDescription = item.phaseDescription
        priority = item.priority
        fileCategory = item.fileCategory
        startAt = item.startAt
        speedLimitKBps = item.speedLimitKBps
        expectedChecksum = item.expectedChecksum
        mediaOptions = item.mediaOptions
        headerCount = item.headers.count
    }

    static func localizedStatus(_ status: DownloadStatus) -> String {
        switch status {
        case .downloading: return NSLocalizedString("status.downloading", value: "Mengunduh", comment: "")
        case .queued: return NSLocalizedString("status.queued", value: "Menunggu", comment: "")
        case .paused: return NSLocalizedString("status.paused", value: "Jeda", comment: "")
        case .completed: return NSLocalizedString("status.done", value: "Selesai", comment: "")
        case .failed: return NSLocalizedString("status.failed", value: "Gagal", comment: "")
        case .seeding: return NSLocalizedString("status.seeding", value: "Seeding", comment: "")
        }
    }

    var isTorrent: Bool { kind == .torrent }
    var isMedia: Bool { kind == .video || kind == .audio }
    var isScheduled: Bool { startAt != nil }
    var isLimited: Bool { speedLimitKBps > 0 }
    var hasChecksum: Bool {
        guard let c = expectedChecksum else { return false }
        return !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var ext: String { (name as NSString).pathExtension.lowercased() }

    var subtitleLine: String {
        let size = formatBytes(totalBytes > 0 ? totalBytes : downloadedBytes)
        if status == .completed, let done = completedAt {
            return "\(size) • \(relativeTimeString(from: done))"
        }
        if status == .downloading {
            return "\(formatBytes(downloadedBytes)) / \(formatBytes(totalBytes)) • \(formatSpeed(speed))"
        }
        if status == .paused {
            return "\(NSLocalizedString("status.paused", value: "Jeda", comment: "")) • \(size)"
        }
        if status == .failed {
            return errorMessage ?? NSLocalizedString("status.failed", value: "Gagal", comment: "")
        }
        return "\(NSLocalizedString("status.queued", value: "Menunggu", comment: "")) • \(size)"
    }
}

/// Kumpulan aksi baris. Satu instance stabil (singleton) dibagikan ke semua
/// row; closure comparison diabaikan saat `Equatable`, jadi identitas objek
/// inilah yang dipakai.
final class DownloadRowActions {
    static let shared = DownloadRowActions()

    let queue: QueueManager

    init(queue: QueueManager = .shared) { self.queue = queue }

    /// Ambil item terbaru dari antrean (bukan snapshot lama) sebelum memanggil
    /// API QueueManager — beberapa metode membaca `kind`/`engineId` dari argumen.
    @MainActor
    func resolved(_ id: UUID) -> DownloadItem? {
        queue.items.first { $0.id == id } ?? queue.history.first { $0.id == id }
    }

    /// QueueManager terisolasi MainActor. Aksi baris dipanggil dari View yang
    /// tidak selalu terisolasi, jadi dispatch ke aktor itu di sini.
    private func act(_ body: @escaping @MainActor () -> Void) {
        // body non-Sendable; bungkus agar aman ditangkap Task @Sendable.
        let box = UncheckedBox(body)
        Task { @MainActor in box.value() }
    }

    func pause(_ id: UUID) { act { if let item = self.resolved(id) { self.queue.pause(item) } } }
    func resume(_ id: UUID) { act { if let item = self.resolved(id) { self.queue.resume(item) } } }
    func retry(_ id: UUID) { act { if let item = self.resolved(id) { self.queue.retry(item) } } }
    func setPriority(_ id: UUID, priority: Int) {
        act { if let item = self.resolved(id) { self.queue.setPriority([item], priority: priority) } }
    }
    func schedule(_ id: UUID, at date: Date?) {
        act { if let item = self.resolved(id) { self.queue.schedule(item, at: date) } }
    }
    func setSpeedLimit(_ id: UUID, kbps: Int) {
        act { if let item = self.resolved(id) { self.queue.setSpeedLimit(item, kbps: kbps) } }
    }
    func setChecksum(_ id: UUID, raw: String) {
        act { if let item = self.resolved(id) { self.queue.setChecksum([item], raw: raw) } }
    }
    func applyMediaOptions(_ id: UUID, options: MediaOptions) {
        act { self.queue.applyMediaOptions(ids: [id], options: options) }
    }
    func cancel(_ id: UUID, deleteFile: Bool) {
        act { if let item = self.resolved(id) { self.queue.cancel(item, deleteFile: deleteFile) } }
    }
    func move(_ id: UUID, before targetID: UUID) {
        act {
            guard let dragged = self.resolved(id), let target = self.resolved(targetID) else { return }
            self.queue.move(dragged, before: target)
        }
    }

    func copyLink(_ id: UUID) {
        act {
            guard let item = self.resolved(id) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.urlString, forType: .string)
        }
    }

    func refreshLink(_ id: UUID) {
        act { if let item = self.resolved(id) { self.queue.beginLinkRefresh(item) } }
    }

    func quickLook(_ id: UUID) {
        act {
            guard let item = self.resolved(id) else { return }
            _ = QuickLookService.shared.toggle(urls: [URL(fileURLWithPath: item.destinationPath)])
        }
    }

    func openFile(_ id: UUID) {
        act {
            guard let item = self.resolved(id) else { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: item.destinationPath))
        }
    }

    func reveal(_ id: UUID) {
        act {
            guard let item = self.resolved(id) else { return }
            NSWorkspace.shared.selectFile(item.destinationPath,
                                          inFileViewerRootedAtPath: (item.destinationPath as NSString).deletingLastPathComponent)
        }
    }
}

// MARK: - Perbarui link kedaluwarsa

/// Sheet kecil untuk menempel URL baru pada item yang sudah punya data parsial.
/// Getto mempertahankan byte yang sudah terunduh lalu memvalidasi ETag/
/// Last-Modified saat melanjutkan, jadi file tidak tercampur versi.
struct LinkRefreshSheet: View {
    let item: DownloadItem
    let onDone: (String) -> Void
    let onCancel: () -> Void

    @State private var urlText: String

    init(item: DownloadItem, onDone: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.item = item
        self.onDone = onDone
        self.onCancel = onCancel
        _urlText = State(initialValue: item.urlString)
    }

    private var isValid: Bool {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(), comps.host != nil else { return false }
        return supportedDownloadSchemes.contains(scheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(NSLocalizedString("refresh.title", value: "Perbarui Link", comment: ""))
                .font(.headline)
            Text(NSLocalizedString("refresh.note",
                value: "Tempel link baru (mis. link bertanda tangan yang belum kedaluwarsa). Data yang sudah terunduh tetap dipakai; Getto memvalidasi ETag/Last-Modified agar tidak mencampur versi file.",
                comment: ""))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("URL", text: $urlText)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .onSubmit { if isValid { onDone(urlText.trimmingCharacters(in: .whitespacesAndNewlines)) } }
            HStack {
                Spacer()
                Button(NSLocalizedString("common.cancel", value: "Batal", comment: ""), role: .cancel) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)
                .noFocusRing()
                Button(NSLocalizedString("refresh.apply", value: "Perbarui", comment: "")) {
                    onDone(urlText.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
                .noFocusRing()
            }
        }
        .padding(20)
        .frame(minWidth: 340, idealWidth: 380)
    }
}
