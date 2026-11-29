import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Kolom daftar: search kaca, judul, kartu unduhan, mode grid

struct DownloadListView: View {
    @ObservedObject var queue: QueueManager
    @ObservedObject var vm: DownloadListViewModel
    @Binding var selectedId: UUID?
    @Binding var detailVisible: Bool

    @State private var showBulkDelete = false
    /// Snapshot item yang dicentang saat tombol tong sampah ditekan, supaya
    /// isi sheet tidak ikut berubah bila seleksi list berubah saat sheet terbuka.
    @State private var pendingDelete: [DownloadItem] = []
    /// Kolom cari ini custom (bukan .searchable), jadi ⌘F memakai @FocusState.
    @FocusState private var searchFocused: Bool

    // MARK: - Undo hapus dari daftar (bukan hapus file)
    /// Salinan penuh item (status/progres/header) sebelum dihapus. `DownloadItem`
    /// adalah struct, jadi `pendingDelete` sudah merupakan snapshot nilai.
    @State private var undoSnapshot: [DownloadItem] = []
    @State private var undoToHistory = false
    @State private var showUndoToast = false
    /// Token unik per toast: menggantinya membatalkan timer lama via `.task(id:)`.
    @State private var undoToken = 0

    var body: some View {
        let displayItems = vm.selection == .history ? queue.history : queue.items
        let list = vm.filtered(displayItems)
        VStack(alignment: .leading, spacing: 12) {
            // Search kaca
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                    .font(.system(size: 14, weight: .medium))
                TextField(
                    NSLocalizedString("search.placeholder", value: "Cari atau tempel link…", comment: ""),
                    text: $vm.searchText
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .focused($searchFocused)
                if !vm.searchText.isEmpty {
                    Button { vm.searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .noFocusRing()
                    .accessibilityLabel(NSLocalizedString("common.clear", value: "Hapus", comment: ""))
                }
                // ⌘F: tombol tak terlihat yang mengalihkan fokus ke kolom cari.
                // Label berupa spasi (bukan EmptyView) agar shortcut tetap
                // terdaftar sebagai perintah menu di macOS 13.
                Button { searchFocused = true } label: { Text(" ") }
                    .keyboardShortcut("f", modifiers: .command)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
            .shadow(color: .black.opacity(0.1), radius: 8, y: 4)
            .padding(.horizontal, 16)
            .padding(.top, 14)

            // Mesin unduh gagal start: beri jalan keluar, jangan diam saja.
            if let engineError = queue.engineError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    Text(engineError).font(.system(size: 11.5)).lineLimit(2)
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

            // Judul + toggle
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.selectionMode ? vm.selectionSubtitle() : vm.title())
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .lineLimit(1)
                    Text(listSubtitle(count: list.count))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    if vm.selectionMode {
                        selectionDoneButton
                    } else {
                        SortMenuButton(vm: vm)
                        layoutButton(grid: false, icon: "list.bullet")
                        layoutButton(grid: true, icon: "square.grid.2x2")
                        selectModeButton
                    }
                }
                .padding(3)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
            }
            .padding(.horizontal, 18)

            // Isi
            if list.isEmpty {
                emptyState
            } else if vm.layoutGrid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(list) { item in
                            DownloadTile(
                                item: item,
                                queue: queue,
                                selected: selectedId == item.id,
                                selectionMode: vm.selectionMode,
                                checked: vm.isChecked(item),
                                onAccessibilitySelect: { handleAccessibilitySelect(item) }
                            )
                            .onTapGesture { handleTap(item) }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                .scrollContentBackground(.hidden)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(list) { item in
                            DownloadCard(
                                item: item,
                                queue: queue,
                                selected: selectedId == item.id,
                                selectionMode: vm.selectionMode,
                                checked: vm.isChecked(item),
                                onAccessibilitySelect: { handleAccessibilitySelect(item) }
                            )
                            .onTapGesture { handleTap(item) }
                            .onDrag { NSItemProvider(object: item.id.uuidString as NSString) }
                            .onDrop(of: [.text], isTargeted: nil) { providers in
                                guard let provider = providers.first else { return false }
                                provider.loadObject(ofClass: NSString.self) { object, _ in
                                    guard let id = object as? String,
                                          let dragged = queue.items.first(where: { $0.id.uuidString == id }) else { return }
                                    DispatchQueue.main.async { queue.move(dragged, before: item) }
                                }
                                return true
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                .scrollContentBackground(.hidden)
            }

            // Baris aksi diletakkan sebagai elemen layout (bukan .overlay):
            // dengan .overlay, kartu yang ada di balik tombol tong sampah
            // tetap menerima klik sehingga tombolnya tidak bisa ditekan.
            if vm.selectionMode && !displayItems.isEmpty {
                selectionBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                    .padding(.top, 6)
            }

            // Toast diletakkan sebagai elemen layout DI BAWAH selection bar,
            // bukan overlay, supaya tidak pernah menutup tombol/tombol aksi.
            if showUndoToast {
                undoToast
                    .task(id: undoToken) {
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        // Task otomatis dibatalkan saat view toast hilang
                        // (view hilang / token berubah / Undo ditekan).
                        guard !Task.isCancelled else { return }
                        await MainActor.run {
                            showUndoToast = false
                            undoSnapshot = []
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.18), value: vm.selectionMode)
        .sheet(isPresented: $showBulkDelete) {
            DeleteDownloadsSheet(
                targets: pendingDelete,
                onDeleteFiles: {
                    // Berkas masuk Sampah -> TIDAK ada undo.
                    let targets = pendingDelete
                    let toHistory = vm.selection == .history
                    if toHistory { queue.removeFromHistory(targets, deleteFiles: true) }
                    else { queue.cancel(targets, deleteFiles: true) }
                    discardUndo()
                    afterBulkDelete()
                },
                onRemoveFromList: {
                    // Snapshot diambil SEBELUM penghapusan: struct value, jadi
                    // status/progres/prioritas/jadwal/header tetap utuh.
                    let snapshot = pendingDelete
                    let toHistory = vm.selection == .history
                    if toHistory { queue.removeFromHistory(snapshot) }
                    else { queue.cancel(snapshot, deleteFiles: false) }
                    afterBulkDelete()
                    showUndo(snapshot: snapshot, toHistory: toHistory)
                }
            )
        }
        .onChange(of: queue.items) { newValue in
            if vm.selection != .history { vm.pruneSelection(newValue) }
        }
        .onChange(of: queue.history) { newValue in
            if vm.selection == .history { vm.pruneSelection(newValue) }
        }
        // Mode pilih tidak berlaku di Riwayat: bersihkan centang saat pindah.
        .onChange(of: vm.selection) { newValue in
            if newValue == .history { vm.exitSelectionMode() }
        }
        .onAppear {
            if vm.selection == .history { vm.exitSelectionMode() }
        }
        .sheet(item: $queue.torrentSelection) { state in
            TorrentFilePickerSheet(
                files: state.files,
                title: state.itemName,
                onDone: { queue.confirmTorrentSelection(indexes: $0) },
                onCancel: { queue.cancelTorrentSelection() }
            )
        }
    }

    // MARK: - Aksi ketuk

    private func afterBulkDelete() {
        pendingDelete = []
        vm.exitSelectionMode()
        selectedId = nil
    }

    // MARK: - Undo helper

    private func showUndo(snapshot: [DownloadItem], toHistory: Bool) {
        guard !snapshot.isEmpty else { return }
        undoSnapshot = snapshot
        undoToHistory = toHistory
        undoToken += 1
        withAnimation(.easeInOut(duration: 0.18)) { showUndoToast = true }
    }

    private func discardUndo() {
        // Token berubah -> .task timer lama dibatalkan; toast pasti hilang.
        undoToken += 1
        showUndoToast = false
        undoSnapshot = []
    }

    private func performUndo() {
        let snapshot = undoSnapshot
        guard !snapshot.isEmpty else { return }
        // Kembali ke tempat asal saat penghapusan (vm.selection == .history
        // pada saat itu), bukan kategori yang sedang aktif sekarang.
        queue.restoreDeleted(snapshot, toHistory: undoToHistory)
        discardUndo()
        selectedId = nil
    }

    private func handleTap(_ item: DownloadItem) {
        if vm.selectionMode {
            vm.toggleCheck(item)
        } else {
            select(item)
        }
    }

    /// Aksi VoiceOver "Buka detail": pilih item (atau centang saat mode pilih)
    /// dan pastikan panel detail terlihat.
    private func handleAccessibilitySelect(_ item: DownloadItem) {
        if vm.selectionMode {
            vm.toggleCheck(item)
        } else {
            select(item)
            detailVisible = true
        }
    }

    private func select(_ item: DownloadItem) {
        selectedId = item.id
        // Lepas fokus dari kontrol/teks agar Space berikutnya = Quick Look,
        // bukan mengaktifkan tombol atau mengetik di kolom cari.
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    // MARK: - Mode pilih

    private var selectModeButton: some View {
        Button { vm.enterSelectionMode() } label: {
            Image(systemName: "checklist")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 36, height: 30)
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
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.primary)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .help(NSLocalizedString("select.done", value: "Selesai", comment: ""))
    }

    private var selectionBar: some View {
        let shown = vm.selection == .history ? queue.history : queue.items
        let list = vm.filtered(shown)
        let checked = vm.checkedItems(from: shown)
        let allOn = vm.allChecked(in: list)
        return HStack(spacing: 10) {
            Button {
                vm.setAllChecked(!allOn, in: list)
            } label: {
                Text(allOn
                     ? NSLocalizedString("select.none", value: "Batal Pilih", comment: "")
                     : NSLocalizedString("select.all", value: "Pilih Semua", comment: ""))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .noFocusRing()

            Text(checkedCountText(checked.count))
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            // Aksi massal untuk semua item yang dicentang.
            Menu {
                batchMenuContent(checked)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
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
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 32, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.red))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .noFocusRing()
            .disabled(checked.isEmpty)
            .opacity(checked.isEmpty ? 0.4 : 1)
            .help(NSLocalizedString("delete.action.files", value: "Hapus File", comment: ""))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
    }

    private func checkedCountText(_ count: Int) -> String {
        String(format: NSLocalizedString("select.count", value: "%d dipilih", comment: ""), count)
    }

    // MARK: - Aksi massal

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
            Button {
                applyBatch { queue.setPriority(checked, priority: 0) }
            } label: {
                Text(NSLocalizedString("priority.high", value: "Tinggi", comment: ""))
            }
            Button {
                applyBatch { queue.setPriority(checked, priority: 1) }
            } label: {
                Text(NSLocalizedString("priority.normal", value: "Normal", comment: ""))
            }
            Button {
                applyBatch { queue.setPriority(checked, priority: 2) }
            } label: {
                Text(NSLocalizedString("priority.low", value: "Rendah", comment: ""))
            }
        } label: {
            Label(NSLocalizedString("batch.priority", value: "Ubah Prioritas", comment: ""), systemImage: "flame")
        }
        Menu {
            Button {
                applyBatch { queue.schedule(checked, at: tomorrowMorning()) }
            } label: {
                Text(NSLocalizedString("batch.tomorrow", value: "Mulai Besok", comment: ""))
            }
            Button {
                applyBatch { queue.schedule(checked, at: nil) }
            } label: {
                Text(NSLocalizedString("batch.noSchedule", value: "Tanpa Jadwal", comment: ""))
            }
        } label: {
            Label(NSLocalizedString("batch.schedule", value: "Jadwalkan", comment: ""), systemImage: "calendar")
        }
        Divider()
        Button {
            vm.exitSelectionMode()
        } label: {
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

    private func layoutButton(grid: Bool, icon: String) -> some View {
        Button { vm.layoutGrid = grid } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(vm.layoutGrid == grid ? .white : .secondary)
                .frame(width: 36, height: 30)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(vm.layoutGrid == grid ? Color.blue : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .help(grid
            ? NSLocalizedString("layout.grid", value: "Tampilan grid", comment: "")
            : NSLocalizedString("layout.list", value: "Tampilan daftar", comment: ""))
    }

    private func listSubtitle(count: Int) -> String {
        let active = queue.items.filter { $0.status == .downloading }.count
        // Pakai terjemahan bundle (bahasa in-app), bukan Locale.preferredLanguages.
        if active > 0 {
            return String(format: NSLocalizedString("list.subtitle.active", value: "%d item • %d sedang berjalan", comment: ""),
                          count, active)
        }
        return String(format: NSLocalizedString("list.subtitle.count", value: "%d item", comment: ""), count)
    }

    // MARK: - Toast Undo

    private var undoToast: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.system(size: 15))
                .foregroundColor(.accentColor)
                .accessibilityHidden(true)
            Text(NSLocalizedString("undo.message", value: "Unduhan dihapus dari daftar.", comment: ""))
                .font(.system(size: 12))
                .foregroundColor(.primary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Button { performUndo() } label: {
                Text(NSLocalizedString("undo.action", value: "Urungkan", comment: ""))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .noFocusRing()
            .frame(minWidth: 28)
            .accessibilityLabel(NSLocalizedString("undo.action", value: "Urungkan", comment: ""))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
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
        case .history:
            return NSLocalizedString("list.empty.history", value: "Riwayat masih kosong.", comment: "")
        case .failed:
            return NSLocalizedString("list.empty.failed", value: "Tidak ada unduhan yang gagal.", comment: "")
        case .active:
            return NSLocalizedString("list.empty.active", value: "Tidak ada unduhan yang sedang berjalan.", comment: "")
        case .queued:
            return NSLocalizedString("list.empty.queued", value: "Tidak ada unduhan dalam antrean.", comment: "")
        case .completed:
            return NSLocalizedString("list.empty.completed", value: "Belum ada unduhan yang selesai.", comment: "")
        default:
            return NSLocalizedString("list.empty", value: "Belum ada unduhan. Tekan + atau ⌘N untuk menambah.", comment: "")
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
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: emptyStateIcon)
                .font(.system(size: 40, weight: .light))
                .foregroundColor(.secondary.opacity(0.8))
                .accessibilityHidden(true)
            Text(emptyStateMessage)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Tombol sortir (popover, bukan Menu)

struct SortMenuButton: View {
    @ObservedObject var vm: DownloadListViewModel
    @State private var showMenu = false

    var body: some View {
        Button { showMenu.toggle() } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 36, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .popover(isPresented: $showMenu, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(NSLocalizedString("sort.title", value: "Urutkan", comment: ""))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                ForEach(SortOrder.allCases, id: \.self) { o in
                    Button {
                        vm.sortOrder = o
                        showMenu = false
                    } label: {
                        HStack {
                            Text(o.label)
                                .font(.system(size: 13))
                                .foregroundColor(.primary)
                            Spacer()
                            if vm.sortOrder == o {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .semibold))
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

// MARK: - Kartu baris unduhan

struct DownloadCard: View {
    let item: DownloadItem
    @ObservedObject var queue: QueueManager
    var selected: Bool
    var selectionMode: Bool = false
    var checked: Bool = false
    /// VoiceOver "Buka detail": pilih item / centang saat mode pilih.
    var onAccessibilitySelect: () -> Void = {}

    @State private var showDeleteSheet = false

    private var highlighted: Bool { selectionMode ? checked : selected }

    var body: some View {
        HStack(spacing: 12) {
            if selectionMode {
                checkmark
            }
            thumb
            VStack(alignment: .leading, spacing: 5) {
                Text(item.fileName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.status == .downloading {
                    HStack(spacing: 8) {
                        CapsuleProgressBar(progress: item.progress)
                        Text("\(Int(item.progress * 100))%")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
                Text(itemSubtitleLine(item))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(item.status == .failed ? 2 : 1)
            }
            Spacer(minLength: 6)
            if !selectionMode {
                trailing
            }
        }
        .padding(12)
        .glassCard(tint: highlighted ? .accentColor : nil, showStroke: highlighted)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(highlighted ? Color.accentColor.opacity(0.9) : Color.clear, lineWidth: 1.5)
        )
        .optionalContextMenu(enabled: !selectionMode) {
            DownloadContextMenuItems(item: item, queue: queue, showDeleteSheet: $showDeleteSheet)
        }
        .sheet(isPresented: $showDeleteSheet) {
            DeleteDownloadsSheet(
                targets: [item],
                onDeleteFiles: { queue.cancel(item, deleteFile: true) },
                onRemoveFromList: { queue.cancel(item) }
            )
        }
        .modifier(CardAccessibility(item: item, queue: queue, selectionMode: selectionMode,
                                    highlighted: highlighted, onAccessibilitySelect: onAccessibilitySelect))
    }

    /// Baris tetap menjadi kontainer (`children: .contain`) supaya tombol
    /// Pause/Resume dan "…" di dalamnya masih bisa dijangkau VoiceOver.
    /// `.combine` sebelumnya meruntuhkan semua anak jadi satu elemen mati.
    private struct CardAccessibility: ViewModifier {
        let item: DownloadItem
        let queue: QueueManager
        let selectionMode: Bool
        let highlighted: Bool
        let onAccessibilitySelect: () -> Void

        func body(content: Content) -> some View {
            let base = content
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(item.fileName), \(itemSubtitleLine(item))")
                .accessibilityAddTraits(highlighted ? .isSelected : [])
                // VoiceOver bisa memilih kartu dan membuka panel detail.
                .accessibilityAction(named: NSLocalizedString("a11y.openDetail", value: "Buka detail", comment: "")) {
                    onAccessibilitySelect()
                }
            if selectionMode {
                base
            } else {
                switch item.status {
                case .downloading, .queued, .seeding:
                    base.accessibilityAction(named: NSLocalizedString("menu.pause", value: "Pause", comment: "")) {
                        queue.pause(item)
                    }
                case .paused, .failed:
                    base.accessibilityAction(named: NSLocalizedString("menu.resume", value: "Resume", comment: "")) {
                        queue.resume(item)
                    }
                case .completed:
                    base
                }
            }
        }
    }

    private var checkmark: some View {
        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 18, weight: .medium))
            .foregroundColor(checked ? Color.accentColor : Color.secondary.opacity(0.7))
    }

    @ViewBuilder
    private var thumb: some View {
        let ext = (item.fileName as NSString).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains(ext),
           item.status == .completed {
            AsyncImage(url: URL(fileURLWithPath: item.destinationPath)) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                FileTile(fileName: item.fileName)
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            FileTile(fileName: item.fileName, showPlayBadge: ["mp4", "mkv", "webm", "mov", "avi"].contains(ext))
        }
    }

    @ViewBuilder
    private var trailing: some View {
        HStack(spacing: 6) {
            switch item.status {
            case .downloading, .queued:
                Button { queue.pause(item) } label: {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.white.opacity(0.28)))
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .help(NSLocalizedString("menu.pause", value: "Pause", comment: ""))
                .accessibilityLabel(NSLocalizedString("menu.pause", value: "Pause", comment: ""))
                .accessibilityHint(NSLocalizedString("a11y.pauseHint", value: "Jeda unduhan ini", comment: ""))
            case .paused, .failed:
                Button { queue.resume(item) } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.accentColor))
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .help(NSLocalizedString("menu.resume", value: "Resume", comment: ""))
                .accessibilityLabel(NSLocalizedString("menu.resume", value: "Resume", comment: ""))
                .accessibilityHint(NSLocalizedString("a11y.resumeHint", value: "Lanjutkan unduhan ini", comment: ""))
            case .completed:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 24))
                    .foregroundColor(.blue)
                    .shadow(color: .blue.opacity(0.4), radius: 4)
            case .seeding:
                Button { queue.pause(item) } label: {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.white.opacity(0.28)))
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .help(NSLocalizedString("menu.pause", value: "Pause", comment: ""))
                .accessibilityLabel(NSLocalizedString("menu.pause", value: "Pause", comment: ""))
            }
            CardMenuButton(item: item, queue: queue)
        }
    }

    // MARK: - Tombol "..." popover (pengganti Menu yang flaky di macOS 13)

    /// Tombol menu deterministik: Button biasa + popover, selalu terbuka saat
    /// diklik (Menu borderless + onTapGesture induk bermasalah di macOS 13).
    struct CardMenuButton: View {
        let item: DownloadItem
        @ObservedObject var queue: QueueManager
        @State private var showMenu = false
        @State private var showDeleteSheet = false

        var body: some View {
            Button { showMenu.toggle() } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.primary.opacity(0.75))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .noFocusRing()
            .popover(isPresented: $showMenu, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 2) {
                    menuRows
                }
                .padding(8)
                .frame(minWidth: 200)
            }
            .sheet(isPresented: $showDeleteSheet) {
                DeleteDownloadsSheet(
                    targets: [item],
                    onDeleteFiles: { queue.cancel(item, deleteFile: true) },
                    onRemoveFromList: { queue.cancel(item) }
                )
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
            if item.status == .downloading || item.status == .queued {
                menuRow("pause.fill", NSLocalizedString("menu.pause", value: "Pause", comment: "")) {
                    dismissThen { queue.pause(item) }
                }
            }
            if item.status == .paused || item.status == .failed {
                menuRow("play.fill", NSLocalizedString("menu.resume", value: "Resume", comment: "")) {
                    dismissThen { queue.resume(item) }
                }
                menuRow("arrow.clockwise", NSLocalizedString("menu.retry", value: "Unduh Ulang", comment: "")) {
                    dismissThen { queue.retry(item) }
                }
            }
            menuRow("link", NSLocalizedString("menu.copyLink", value: "Salin Link", comment: "")) {
                dismissThen {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.urlString, forType: .string)
                }
            }
            if item.status == .queued || item.status == .paused || item.status == .downloading {
                Divider()
                menuRow("flame", NSLocalizedString("priority.high", value: "Tinggi", comment: "")) {
                    dismissThen { queue.setPriority([item], priority: 0) }
                }
                menuRow("equal", NSLocalizedString("priority.normal", value: "Normal", comment: "")) {
                    dismissThen { queue.setPriority([item], priority: 1) }
                }
                menuRow("arrow.down", NSLocalizedString("priority.low", value: "Rendah", comment: "")) {
                    dismissThen { queue.setPriority([item], priority: 2) }
                }
            }
            if item.status == .completed {
                menuRow("eye", NSLocalizedString("menu.quickLook", value: "Quick Look", comment: "")) {
                    dismissThen { _ = QuickLookService.shared.toggle(urls: [URL(fileURLWithPath: item.destinationPath)]) }
                }
                menuRow("doc.on.doc", NSLocalizedString("menu.openFile", value: "Buka File", comment: "")) {
                    dismissThen { NSWorkspace.shared.open(URL(fileURLWithPath: item.destinationPath)) }
                }
                menuRow("magnifyingglass", NSLocalizedString("menu.showFinder", value: "Tampilkan di Finder", comment: "")) {
                    dismissThen {
                        NSWorkspace.shared.selectFile(item.destinationPath, inFileViewerRootedAtPath: (item.destinationPath as NSString).deletingLastPathComponent)
                    }
                }
            }
            Divider()
            menuRow("trash", NSLocalizedString("menu.delete", value: "Hapus", comment: ""), destructive: true) {
                dismissThen { showDeleteSheet = true }
            }
        }

        private func menuRow(_ icon: String, _ title: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Label(title, systemImage: icon)
                    .font(.system(size: 13))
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

}

// MARK: - Menu konteks bersama (mode daftar & grid memakai satu daftar aksi)

struct DownloadContextMenuItems: View {
    let item: DownloadItem
    @ObservedObject var queue: QueueManager
    @Binding var showDeleteSheet: Bool

    var body: some View {
        if item.status == .downloading || item.status == .queued || item.status == .seeding {
            Button(NSLocalizedString("menu.pause", value: "Pause", comment: "")) { queue.pause(item) }
        }
        if item.status == .paused || item.status == .failed {
            Button(NSLocalizedString("menu.resume", value: "Resume", comment: "")) { queue.resume(item) }
            Button(NSLocalizedString("menu.retry", value: "Unduh Ulang", comment: "")) { queue.retry(item) }
        }
        Button(NSLocalizedString("menu.copyLink", value: "Salin Link", comment: "")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.urlString, forType: .string)
        }
        if item.status == .queued || item.status == .paused || item.status == .downloading {
            Divider()
            Button(NSLocalizedString("priority.high", value: "Tinggi", comment: "")) {
                queue.setPriority([item], priority: 0)
            }
            Button(NSLocalizedString("priority.normal", value: "Normal", comment: "")) {
                queue.setPriority([item], priority: 1)
            }
            Button(NSLocalizedString("priority.low", value: "Rendah", comment: "")) {
                queue.setPriority([item], priority: 2)
            }
        }
        if item.status == .completed {
            Button(NSLocalizedString("menu.quickLook", value: "Quick Look", comment: "")) {
                _ = QuickLookService.shared.toggle(urls: [URL(fileURLWithPath: item.destinationPath)])
            }
            Button(NSLocalizedString("menu.openFile", value: "Buka File", comment: "")) {
                NSWorkspace.shared.open(URL(fileURLWithPath: item.destinationPath))
            }
            Button(NSLocalizedString("menu.showFinder", value: "Tampilkan di Finder", comment: "")) {
                NSWorkspace.shared.selectFile(item.destinationPath,
                                              inFileViewerRootedAtPath: (item.destinationPath as NSString).deletingLastPathComponent)
            }
        }
        Divider()
        Button(NSLocalizedString("menu.delete", value: "Hapus", comment: ""), role: .destructive) {
            showDeleteSheet = true
        }
    }
}

// MARK: - Tile grid kompak

struct DownloadTile: View {
    let item: DownloadItem
    @ObservedObject var queue: QueueManager
    var selected: Bool
    var selectionMode: Bool = false
    var checked: Bool = false
    /// VoiceOver "Buka detail": pilih item / centang saat mode pilih.
    var onAccessibilitySelect: () -> Void = {}

    @State private var showDeleteSheet = false

    private var highlighted: Bool { selectionMode ? checked : selected }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if selectionMode {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(checked ? Color.accentColor : Color.secondary.opacity(0.7))
                }
                FileTile(fileName: item.fileName, size: 40)
                Spacer()
                if !selectionMode {
                    if item.status == .completed {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(.blue).font(.system(size: 20))
                    } else if item.status == .failed {
                        Image(systemName: "exclamationmark.circle.fill").foregroundColor(.red).font(.system(size: 20))
                    } else {
                        DownloadCard.CardMenuButton(item: item, queue: queue)
                    }
                }
            }
            Text(item.fileName)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(2)
                .truncationMode(.middle)
            if item.status == .downloading {
                CapsuleProgressBar(progress: item.progress, height: 5)
                Text("\(Int(item.progress * 100))% • \(formatSpeed(item.speedBytesPerSec))")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            } else {
                Text(itemSubtitleLine(item))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .glassCard(tint: highlighted ? .accentColor : nil, showStroke: highlighted)
        .optionalContextMenu(enabled: !selectionMode) {
            DownloadContextMenuItems(item: item, queue: queue, showDeleteSheet: $showDeleteSheet)
        }
        .sheet(isPresented: $showDeleteSheet) {
            DeleteDownloadsSheet(
                targets: [item],
                onDeleteFiles: { queue.cancel(item, deleteFile: true) },
                onRemoveFromList: { queue.cancel(item) }
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.fileName), \(itemSubtitleLine(item))")
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .accessibilityAction(named: NSLocalizedString("a11y.openDetail", value: "Buka detail", comment: "")) {
            onAccessibilitySelect()
        }
    }
}
