import Foundation
import Combine
import SwiftUI

/// Tiga tampilan daftar: kartu, grid, dan tabel kompak.
enum DownloadLayout: String, CaseIterable {
    case list
    case grid
    case table

    var icon: String {
        switch self {
        case .list: return "list.bullet"
        case .grid: return "square.grid.2x2"
        case .table: return "tablecells"
        }
    }
}

enum SortOrder: String, CaseIterable {
    case newest
    case oldest
    case az
    case za
    case biggest
    case smallest
    case priority
    case fastest
    case progress
    case eta

    var label: String {
        switch self {
        case .newest: return NSLocalizedString("sort.newest", value: "Terbaru", comment: "")
        case .oldest: return NSLocalizedString("sort.oldest", value: "Terlama", comment: "")
        case .az: return "A–Z"
        case .za: return "Z–A"
        case .biggest: return NSLocalizedString("sort.biggest", value: "Ukuran terbesar", comment: "")
        case .smallest: return NSLocalizedString("sort.smallest", value: "Ukuran terkecil", comment: "")
        case .priority: return NSLocalizedString("sort.priority", value: "Prioritas", comment: "")
        case .fastest: return NSLocalizedString("sort.speed", value: "Kecepatan", comment: "")
        case .progress: return NSLocalizedString("sort.progress", value: "Progres", comment: "")
        case .eta: return NSLocalizedString("sort.eta", value: "ETA tercepat", comment: "")
        }
    }
}

/// Filter daftar unduhan berdasarkan sidebar + pencarian.
final class DownloadListViewModel: ObservableObject {
    static let shared = DownloadListViewModel()

    @Published var selection: SidebarSelection = .all
    @Published var searchText: String = ""
    @Published var selectedId: UUID?
    /// Pilihan tata letak dipersisten lintas peluncuran (list / grid / table).
    @Published var layout: DownloadLayout =
        DownloadLayout(rawValue: UserDefaults.standard.string(forKey: "getto.layout") ?? DownloadLayout.list.rawValue) ?? .list {
        didSet { UserDefaults.standard.set(layout.rawValue, forKey: "getto.layout") }
    }
    /// Kompatibilitas dengan pemanggil lama; kini merupakan proyeksi `layout`.
    var layoutGrid: Bool {
        get { layout == .grid }
        set { layout = newValue ? .grid : .list }
    }

    // MARK: - Filter lanjutan (situs, rentang tanggal, rentang ukuran)

    @Published var filterSite: String = ""
    @Published var filterFromDate: Date?
    @Published var filterToDate: Date?
    /// 0 = tanpa batas bawah / atas.
    @Published var filterMinSize: Int64 = 0
    @Published var filterMaxSize: Int64 = 0

    var hasAdvancedFilters: Bool {
        !filterSite.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || filterFromDate != nil || filterToDate != nil
            || filterMinSize > 0 || filterMaxSize > 0
    }

    func resetAdvancedFilters() {
        filterSite = ""
        filterFromDate = nil
        filterToDate = nil
        filterMinSize = 0
        filterMaxSize = 0
    }

    /// Hasil filter yang di-cache. Dihitung ulang hanya bila sumber atau
    /// salah satu input filter berubah (lihat `refreshDisplayItems`).
    @Published private(set) var displayItems: [DownloadItem] = []
    private var cachedSignature: Int = 0

    /// Tanda tangan murah yang mencakup nilai yang dipakai filter/sort/row.
    /// Memakai `Hasher` (bukan string gabungan) agar tidak mengalokasikan
    /// string sepanjang seluruh daftar pada tiap render.
    private func signature(_ items: [DownloadItem]) -> Int {
        var h = Hasher()
        for item in items {
            h.combine(item.id)
            h.combine(item.status)
            h.combine(item.downloadedBytes)
            h.combine(item.speedBytesPerSec)
            h.combine(item.etaSeconds)
            h.combine(item.priority)
            h.combine(item.fileName)
            h.combine(item.totalBytes)
            h.combine(item.createdAt)
            // Field yang dipakai filter/urutkan: tanpa ini daftar basi setelah
            // "Perbarui Link", ubah jadwal, batas kecepatan, atau status gagal.
            h.combine(item.urlString)
            h.combine(item.startAt)
            h.combine(item.speedLimitKBps)
            h.combine(item.completedAt)
            h.combine(item.errorMessage)
        }
        return h.finalize()
    }

    func refreshDisplayItems(_ source: [DownloadItem]) {
        let sig = signature(source)
        let next = filteredAdvanced(source)
        cachedSignature = sig
        guard next != displayItems else { return }
        displayItems = next
    }

    /// Cache aman: hasil filter dipakai ulang hanya bila tanda tangan sumber
    /// (id + status + progres + kecepatan) masih identik.
    func displayItems(for source: [DownloadItem]) -> [DownloadItem] {
        if signature(source) == cachedSignature { return displayItems }
        return filteredAdvanced(source)
    }

    /// Mode multi-pilih: kartu menampilkan centang, baris aksi bawah aktif.
    @Published var selectionMode: Bool = false
    /// Unduhan yang dicentang saat mode pilih aktif.
    @Published var selectedIds: Set<UUID> = []
    @Published var sortOrder: SortOrder = SortOrder(rawValue: UserDefaults.standard.string(forKey: "getto.sort") ?? SortOrder.newest.rawValue) ?? .newest {
        didSet { UserDefaults.standard.set(sortOrder.rawValue, forKey: "getto.sort") }
    }

    // MARK: - Mode pilih

    var hasChecked: Bool { !selectedIds.isEmpty }

    func enterSelectionMode() { selectionMode = true }

    func exitSelectionMode() {
        selectionMode = false
        selectedIds.removeAll()
    }

    func isChecked(_ item: DownloadItem) -> Bool { selectedIds.contains(item.id) }

    /// Varian ber-id dipakai row model (row tidak memegang DownloadItem penuh).
    func isCheckedId(_ id: UUID) -> Bool { selectedIds.contains(id) }

    func toggleCheck(_ item: DownloadItem) { toggleCheckId(item.id) }

    func toggleCheckId(_ id: UUID) {
        if selectedIds.contains(id) { selectedIds.remove(id) }
        else { selectedIds.insert(id) }
    }

    /// Pilih semua unduhan yang sedang terlihat (hasil filter + pencarian).
    func setAllChecked(_ checked: Bool, in list: [DownloadItem]) {
        if checked {
            selectedIds.formUnion(list.map(\.id))
        } else {
            selectedIds.subtract(list.map(\.id))
        }
    }

    func allChecked(in list: [DownloadItem]) -> Bool {
        !list.isEmpty && list.allSatisfy { selectedIds.contains($0.id) }
    }

    /// Unduhan yang dicentang, urut sesuai antrean.
    func checkedItems(from items: [DownloadItem]) -> [DownloadItem] {
        items.filter { selectedIds.contains($0.id) }
    }

    /// Buang id yang sudah tidak ada di antrean (setelah unduhan dihapus).
    /// Mode pilih TIDAK dimatikan hanya karena belum ada yang dicentang —
    /// kalau begitu mode akan langsung hilang saat baru dinyalakan.
    func pruneSelection(_ items: [DownloadItem]) {
        guard !selectedIds.isEmpty else { return }
        let alive = Set(items.map(\.id))
        let pruned = selectedIds.intersection(alive)
        guard pruned != selectedIds else { return }
        selectedIds = pruned
        if selectedIds.isEmpty { selectionMode = false }
    }

    func filtered(_ items: [DownloadItem]) -> [DownloadItem] {
        var list = items
        switch selection {
        case .all, .history: break
        case .active: list = list.filter { $0.status == .downloading }
        case .queued: list = list.filter { $0.status == .queued || $0.status == .paused }
        case .completed: list = list.filter { $0.status == .completed }
        case .torrents: list = list.filter { $0.isTorrent }
        case .media: list = list.filter { $0.isMedia }
        case .failed: list = list.filter { $0.status == .failed }
        case .documents, .archives, .images, .music, .videos, .apps:
            list = list.filter { $0.fileCategory == selection }
        }
        if !searchText.isEmpty {
            let q = searchText.lowercased()
            list = list.filter { $0.fileName.lowercased().contains(q) || $0.urlString.lowercased().contains(q) }
        }
        return sortItems(list)
    }

    /// Filter lanjutan: situs asal, rentang tanggal dibuat, dan rentang ukuran.
    /// `filtered` sengaja tidak diubah agar pemanggil lama tetap bekerja.
    func filteredAdvanced(_ items: [DownloadItem]) -> [DownloadItem] {
        var list = filtered(items)
        let site = filterSite.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !site.isEmpty {
            list = list.filter { $0.websiteHost.lowercased().contains(site) || $0.urlString.lowercased().contains(site) }
        }
        if let from = filterFromDate {
            list = list.filter { $0.createdAt >= from }
        }
        if let to = filterToDate {
            // Hingga akhir hari yang dipilih.
            let end = Calendar.current.date(byAdding: .day, value: 1, to: to) ?? to
            list = list.filter { $0.createdAt < end }
        }
        if filterMinSize > 0 {
            list = list.filter { effectiveSize($0) >= filterMinSize }
        }
        if filterMaxSize > 0 {
            list = list.filter { effectiveSize($0) <= filterMaxSize }
        }
        return list
    }

    private func effectiveSize(_ item: DownloadItem) -> Int64 {
        max(item.totalBytes, item.downloadedBytes)
    }

    func sortItems(_ list: [DownloadItem]) -> [DownloadItem] {
        switch sortOrder {
        case .newest:
            return list.sorted { $0.createdAt > $1.createdAt }
        case .oldest:
            return list.sorted { $0.createdAt < $1.createdAt }
        case .az:
            return list.sorted { $0.fileName.localizedCaseInsensitiveCompare($1.fileName) == .orderedAscending }
        case .za:
            return list.sorted { $0.fileName.localizedCaseInsensitiveCompare($1.fileName) == .orderedDescending }
        case .biggest:
            return list.sorted { effectiveSize($0) > effectiveSize($1) }
        case .smallest:
            return list.sorted { effectiveSize($0) < effectiveSize($1) }
        case .priority:
            return list.sorted {
                if $0.priority != $1.priority { return $0.priority < $1.priority }
                return $0.createdAt > $1.createdAt
            }
        case .fastest:
            return list.sorted {
                if $0.speedBytesPerSec != $1.speedBytesPerSec { return $0.speedBytesPerSec > $1.speedBytesPerSec }
                return $0.createdAt > $1.createdAt
            }
        case .progress:
            return list.sorted {
                if $0.progress != $1.progress { return $0.progress > $1.progress }
                return $0.createdAt > $1.createdAt
            }
        case .eta:
            // Item tanpa ETA diletakkan di akhir; yang punya ETA diurut tercepat.
            return list.sorted {
                let a = $0.etaSeconds > 0 ? $0.etaSeconds : Int64.max
                let b = $1.etaSeconds > 0 ? $1.etaSeconds : Int64.max
                if a != b { return a < b }
                return $0.createdAt > $1.createdAt
            }
        }
    }

    /// Judul header saat mode multi-pilih aktif.
    func selectionSubtitle() -> String {
        if selectedIds.isEmpty {
            return NSLocalizedString("select.title", value: "Pilih Unduhan", comment: "")
        }
        return String(format: NSLocalizedString("select.titleCount", value: "%d Dipilih", comment: ""), selectedIds.count)
    }

    func title() -> String {
        switch selection {
        case .all: return NSLocalizedString("sidebar.all", value: "Semua Unduhan", comment: "")
        case .history: return NSLocalizedString("sidebar.history", value: "Riwayat", comment: "")
        case .active: return NSLocalizedString("sidebar.active", value: "Sedang Berjalan", comment: "")
        case .queued: return NSLocalizedString("sidebar.queued", value: "Dalam Antrean", comment: "")
        case .completed: return NSLocalizedString("sidebar.done", value: "Selesai", comment: "")
        case .torrents: return NSLocalizedString("sidebar.torrent", value: "Torrent", comment: "")
        case .media: return NSLocalizedString("sidebar.media", value: "Video & Audio", comment: "")
        case .failed: return NSLocalizedString("sidebar.failed", value: "Gagal", comment: "")
        case .documents: return NSLocalizedString("cat.documents", value: "Dokumen", comment: "")
        case .archives: return NSLocalizedString("cat.archives", value: "Arsip", comment: "")
        case .images: return NSLocalizedString("cat.images", value: "Gambar", comment: "")
        case .music: return NSLocalizedString("cat.music", value: "Musik", comment: "")
        case .videos: return NSLocalizedString("cat.videos", value: "Video", comment: "")
        case .apps: return NSLocalizedString("cat.apps", value: "Aplikasi", comment: "")
        }
    }
}
