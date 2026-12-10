import Foundation

// MARK: - Status & Jenis Unduhan

enum DownloadStatus: String, Codable, CaseIterable {
    case queued
    case downloading
    case paused
    case completed
    case failed
    case seeding
}

enum DownloadKind: String, Codable {
    case http
    case video
    case audio
    case torrent
}

enum SidebarSelection: String, Hashable, CaseIterable {
    case all
    case history
    case active
    case queued
    case completed
    case torrents
    case media
    case failed
    case documents
    case archives
    case images
    case music
    case videos
    case apps
}

// MARK: - DownloadItem

struct DownloadItem: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var urlString: String
    var fileName: String
    var destinationPath: String
    var kind: DownloadKind = .http
    var status: DownloadStatus = .queued
    var totalBytes: Int64 = 0
    var downloadedBytes: Int64 = 0
    var speedBytesPerSec: Int64 = 0
    var etaSeconds: Int64 = 0
    var createdAt: Date = Date()
    var completedAt: Date?
    var errorMessage: String?
    /// Penanda bahwa header sensitif item ini disimpan di Keychain.
    /// Dipakai supaya `loadQueue` tidak perlu memanggil SecItemCopyMatching
    /// untuk SETIAP item saat aplikasi dibuka (ratusan item = startup macet).
    var hasStoredSecrets: Bool = false
    /// Engine-specific identifier (aria2 gid)
    var engineId: String?
    var numSeeds: Int = 0
    var numPeers: Int = 0
    var uploadSpeed: Int64 = 0
    var ratio: Double = 0
    var phaseDescription: String?
    /// Pilihan file di dalam torrent. Dulu diselundupkan lewat `phaseDescription`
    /// sehingga hilang saat metadata magnet di-handoff ke gid baru.
    var selectedTorrentFileIndexes: [Int]?
    /// Batas kecepatan per item (KB/s). 0 = pakai batas global.
    var speedLimitKBps: Int = 0
    /// Jadwal mulai unduhan. nil = mulai segera.
    var startAt: Date?
    /// Opsi media khusus untuk unduhan ini. nil = pakai default Pengaturan.
    var mediaOptions: MediaOptions?
    /// Header HTTP kustom per item (Cookie dari browser, Referer, auth, dsb).
    /// Disimpan di antrean agar tetap dipakai setelah restart.
    var headers: [String: String] = [:]
    /// Checksum yang diharapkan (`md5:…` / `sha256:…`). Diverekasi pasca unduh.
    var expectedChecksum: String?
    /// Prioritas antrean: 0 = tinggi, 1 = normal, 2 = rendah.
    var priority: Int = 1
    /// Validator server saat data parsial mulai diunduh. Dipakai untuk
    /// memastikan resume tidak mencampur dua versi file yang berbeda.
    var remoteETag: String?
    var remoteLastModified: String?
    /// Server mendukung byte range (bisa resume / multi-koneksi). nil = belum tahu.
    var acceptsRanges: Bool?
    /// Peringatan keamanan terakhir (sertifikat server bermasalah, nama file
    /// menipu, dst). Ditampilkan di panel detail, bukan menggagalkan diam-diam.
    var securityWarning: String?
    /// Mirror tambahan dari Metalink (`.metalink`/`.meta4`). aria2 mencoba
    /// semua URL untuk file yang sama.
    var mirrorURLs: [String] = []

    // Decoding toleran: antrean lama tanpa field baru tetap terbaca.
    init(urlString: String, fileName: String, destinationPath: String,
         kind: DownloadKind = .http, status: DownloadStatus = .queued,
         headers: [String: String] = [:]) {
        self.urlString = urlString
        self.fileName = fileName
        self.destinationPath = destinationPath
        self.kind = kind
        self.status = status
        self.headers = headers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        urlString = try c.decodeIfPresent(String.self, forKey: .urlString) ?? ""
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? "unduhan"
        destinationPath = try c.decodeIfPresent(String.self, forKey: .destinationPath) ?? ""
        kind = try c.decodeIfPresent(DownloadKind.self, forKey: .kind) ?? .http
        status = try c.decodeIfPresent(DownloadStatus.self, forKey: .status) ?? .queued
        totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
        downloadedBytes = try c.decodeIfPresent(Int64.self, forKey: .downloadedBytes) ?? 0
        speedBytesPerSec = try c.decodeIfPresent(Int64.self, forKey: .speedBytesPerSec) ?? 0
        etaSeconds = try c.decodeIfPresent(Int64.self, forKey: .etaSeconds) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        engineId = try c.decodeIfPresent(String.self, forKey: .engineId)
        numSeeds = try c.decodeIfPresent(Int.self, forKey: .numSeeds) ?? 0
        numPeers = try c.decodeIfPresent(Int.self, forKey: .numPeers) ?? 0
        uploadSpeed = try c.decodeIfPresent(Int64.self, forKey: .uploadSpeed) ?? 0
        ratio = try c.decodeIfPresent(Double.self, forKey: .ratio) ?? 0
        phaseDescription = try c.decodeIfPresent(String.self, forKey: .phaseDescription)
        selectedTorrentFileIndexes = try c.decodeIfPresent([Int].self, forKey: .selectedTorrentFileIndexes)
        speedLimitKBps = try c.decodeIfPresent(Int.self, forKey: .speedLimitKBps) ?? 0
        startAt = try c.decodeIfPresent(Date.self, forKey: .startAt)
        mediaOptions = try c.decodeIfPresent(MediaOptions.self, forKey: .mediaOptions)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        expectedChecksum = try c.decodeIfPresent(String.self, forKey: .expectedChecksum)
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 1
        remoteETag = try c.decodeIfPresent(String.self, forKey: .remoteETag)
        remoteLastModified = try c.decodeIfPresent(String.self, forKey: .remoteLastModified)
        acceptsRanges = try c.decodeIfPresent(Bool.self, forKey: .acceptsRanges)
        securityWarning = try c.decodeIfPresent(String.self, forKey: .securityWarning)
        mirrorURLs = try c.decodeIfPresent([String].self, forKey: .mirrorURLs) ?? []
    }

    var progress: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, Double(downloadedBytes) / Double(totalBytes))
    }

    var isTorrent: Bool { kind == .torrent }
    var isMedia: Bool { kind == .video || kind == .audio }

    /// Kategori file untuk sidebar, berdasarkan ekstensi.
    var fileCategory: SidebarSelection {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "app", "dmg", "pkg", "iso":
            return .apps
        case "pdf", "doc", "docx", "txt", "rtf", "md", "xls", "xlsx", "ppt", "pptx", "csv", "epub":
            return .documents
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz":
            return .archives
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "tiff", "bmp":
            return .images
        case "mp3", "m4a", "opus", "flac", "wav", "aac", "ogg":
            return .music
        case "mp4", "mkv", "webm", "mov", "avi":
            return .videos
        default:
            return .all
        }
    }

    /// Host situs asal (tanpa www.), untuk baris info Sumber.
    var websiteHost: String {
        guard let url = URL(string: urlString) else { return "—" }
        if url.scheme?.lowercased() == "magnet" { return "magnet" }
        if url.isFileURL {
            return NSLocalizedString("detail.localOnly", value: "Berkas lokal", comment: "")
        }
        guard let host = url.host, !host.isEmpty else { return "—" }
        return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    }

    static func fileNameFrom(urlString: String) -> String {
        guard let url = URL(string: urlString) else { return "unduhan" }
        let last = url.lastPathComponent
        if !last.isEmpty && last != "/" { return last.removingPercentEncoding ?? last }
        return url.host ?? "unduhan"
    }

    /// Karakter kontrol bidi (RLO/LRO/isolate) bisa membalik tampilan nama
    /// file sehingga `invoice\u{202E}fdp.exe` terlihat seperti `invoice.exe.pdf`.
    static func isBidiControl(_ c: Unicode.Scalar) -> Bool {
        (0x202A...0x202E).contains(c.value) || (0x2066...0x2069).contains(c.value)
            || c.value == 0x200E || c.value == 0x200F || c.value == 0x061C
    }

    static func containsBidiControl(_ name: String) -> Bool {
        name.unicodeScalars.contains { isBidiControl($0) }
    }

    /// Sanitasi nama file: cegah path traversal & karakter ilegal.
    static func sanitizedFileName(_ name: String) -> String {
        // Buang SEMUA kontrol C0/DEL dan kontrol bidi — bukan hanya di ujung —
        // agar nama file dari Content-Disposition tidak bisa dipakai untuk log
        // forging atau menyamarkan ekstensi.
        let controlFree = String(name.unicodeScalars.filter {
            !($0.value < 0x20 || $0.value == 0x7F) && !isBidiControl($0)
        })
        var s = controlFree.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Hapus ".." untuk cegah traversal
        while s.contains("..") { s = s.replacingOccurrences(of: "..", with: "_") }
        if s.isEmpty { s = "unduhan" }
        // Batasi panjang dalam BYTE UTF-8 (APFS: 255 byte). Pemotongan per
        // karakter bisa memecah sequence multibyte dan tetap melebihi limit.
        let maxBytes = 240
        if s.utf8.count > maxBytes {
            while s.utf8.count > maxBytes { s.removeLast() }
        }
        return s
    }
}
