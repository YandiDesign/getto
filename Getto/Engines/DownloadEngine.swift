import Foundation
import CryptoKit

/// Protokol umum agar mesin unduh bisa diganti tanpa mengubah UI.
protocol DownloadEngine: AnyObject {
    /// Tambah unduhan baru, kembalikan ID internal engine (mis. aria2 gid).
    /// headers: header HTTP kustom (Cookie/Referer dari browser, auth, dsb).
    func add(urlString: String, fileName: String, destinationDirectory: String, segments: Int,
             headers: [String: String], checksum: ExpectedChecksum?,
             minSplitSize: Int64, mirrors: [String]) async throws -> String
    func pause(engineId: String) async throws
    func resume(engineId: String) async throws
    func cancel(engineId: String) async throws
    /// Status terkini; kembalikan nil bila gid sudah tidak dikenal (selesai & dibersihkan).
    func status(engineId: String) async throws -> EngineStatus?
}

struct EngineStatus {
    var totalBytes: Int64
    var downloadedBytes: Int64
    var speedBytesPerSec: Int64
    var etaSeconds: Int64
    var numSeeds: Int
    var numPeers: Int
    var uploadSpeed: Int64
    var isComplete: Bool
    var errorMessage: String?
    /// Magnet tanpa metadata: aria2 lebih dulu mengunduh metadata (.torrent),
    /// lalu MEMINDAHKAN isi torrent ke gid baru. Unduhan metadata itu sendiri
    /// dilaporkan `complete`, jadi `isComplete` pada fase itu bukan berarti
    /// torrent selesai. Nilai ini = gid unduhan isi yang sebenarnya
    /// (isi `followedBy` dari aria2).
    var followsGid: String?
    /// Path file yang sedang diunduh (untuk menunjuk hasil yang sebenarnya).
    var filePaths: [String] = []
    /// True bila torrent >1 file (aria2 membuat folder, bukan file tunggal).
    var isMultiFileTorrent: Bool = false
    /// True bila endpoint lokal sudah menjadi seeder. aria2 melaporkan
    /// `status: active` selama seeding, bukan `complete`.
    var isSeeder: Bool = false
    /// Total bytes terunggah dari aria2 `uploadLength` (dipakai rasio torrent).
    var uploadLength: Int64 = 0
    /// Total bytes terunduh dari aria2 `downloadLength`.
    var downloadLength: Int64 = 0
}

enum EngineError: LocalizedError {
    case binaryNotFound(String)
    case launchFailed(String)
    case rpcFailed(String)
    case invalidURL
    case userFriendly(String)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound(let n): return String(format: NSLocalizedString("err.nobinary", value: "Mesin %@ tidak ditemukan di dalam aplikasi. Instal ulang Getto.", comment: ""), n)
        case .launchFailed(let s): return String(format: NSLocalizedString("err.launch", value: "Gagal menjalankan mesin: %@", comment: ""), s)
        case .rpcFailed(let s): return String(format: NSLocalizedString("err.rpc", value: "Komunikasi mesin gagal: %@", comment: ""), s)
        case .invalidURL: return NSLocalizedString("err.invalidurl", value: "Tautan tidak valid. Periksa kembali URL-nya.", comment: "")
        case .userFriendly(let s): return s
        }
    }
}

/// Deteksi halaman tantangan Cloudflare ("Just a moment...") dari cuplikan body.
/// Murni (bisa diuji): true bila status khas Cloudflare DAN ada penanda.
func isCloudflareChallenge(statusCode: Int, bodySnippet: String) -> Bool {
    // Beberapa situs membalas 200/429 untuk interstitial yang sama, jadi jangan
    // hanya andalkan status 403/503.
    guard [200, 401, 403, 429, 503].contains(statusCode) else { return false }
    let b = bodySnippet.lowercased()
    let markers = ["just a moment", "challenges.cloudflare.com", "cf_chl", "cf-chl",
                   "cf-browser-verification", "challenge-platform", "cloudflare ray id",
                   "attention required! | cloudflare", "enable javascript and cookies"]
    return markers.contains { b.contains($0) }
}

/// True bila pesan error aria2/IPC menandakan penolakan akses (403/401/…)
    /// — dipakai sebagai pemicu verifikasi Cloudflare.
func looksLikeAccessDenied(_ message: String) -> Bool {
    let m = message.lowercased()
    let needles = ["403", "401", "access denied", "forbidden", "authorization failed",
                   "unauthorized", "not authorized", "permission denied"]
    return needles.contains { m.contains($0) }
}

/// Normalisasi link Google Drive menjadi URL download langsung.
/// File besar Drive menampilkan halaman konfirmasi virus-scan bila tanpa
/// `confirm=t` (hasilnya halaman HTML kecil, bukan file) — tidak ada batasan
/// ukuran di Getto; yang gagal itu interstisialnya. Murni (bisa diuji).
/// - drive.google.com/file/d/<id>/... → uc?export=download&id=<id>&confirm=t
/// - drive.google.com/uc?export=download&id=<id> → tambah confirm=t bila belum ada
/// - drive.google.com/open?id=<id> → bentuk uc + confirm=t
/// - drive.usercontent.google.com/download?id=<id> → tambah confirm=t bila belum ada
/// - bukan Drive → nil
func googleDriveDirectURL(_ raw: String) -> String? {
    guard var comps = URLComponents(string: raw),
          let host = comps.host?.lowercased() else { return nil }
    let isDrive = host == "drive.google.com" || host.hasSuffix(".drive.google.com")
    let isUserContent = host == "drive.usercontent.google.com"
    guard isDrive || isUserContent else { return nil }
    let items = comps.queryItems ?? []
    func q(_ name: String) -> String? {
        items.first(where: { $0.name == name })?.value
    }
    func withConfirm(_ base: String, id: String, extra: [URLQueryItem] = []) -> String? {
        guard var c = URLComponents(string: base) else { return nil }
        c.queryItems = [URLQueryItem(name: "export", value: "download"),
                        URLQueryItem(name: "id", value: id),
                        URLQueryItem(name: "confirm", value: "t")] + extra
        return c.url?.absoluteString
    }
    if isDrive {
        // /file/d/<id>/...
        let parts = comps.path.split(separator: "/").map(String.init)
        if parts.count >= 3, parts[0] == "file", parts[1] == "d" {
            let id = parts[2]
            guard !id.isEmpty else { return nil }
            return withConfirm("https://drive.google.com/uc", id: id)
        }
        if comps.path == "/open", let id = q("id"), !id.isEmpty {
            return withConfirm("https://drive.google.com/uc", id: id)
        }
    }
    // /uc atau /download yang kurang confirm=t (sertakan param lain apa adanya).
    // /uc butuh export=download; /download usercontent langsung mengunduh.
    if (comps.path == "/uc" || comps.path == "/download"),
       let id = q("id"), !id.isEmpty,
       comps.path == "/download" || (q("export") ?? "") == "download",
       q("confirm") == nil {
        comps.queryItems = (items + [URLQueryItem(name: "confirm", value: "t")])
        return comps.url?.absoluteString
    }
    return nil
}
func friendlyErrorMessage(_ raw: String) -> String {
    let t = { (key: String, fallback: String) in NSLocalizedString(key, value: fallback, comment: "") }
    let r = raw.lowercased()
    if r.contains("drm") || r.contains("fairplay") || r.contains("sample-aes") {
        return t("err.drm", "Stream ini dilindungi DRM sehingga tidak bisa diunduh. Getto hanya mendukung HLS/DASH tanpa DRM.")
    }
    if r.contains("private video") || r.contains("login required") { return t("err.private", "Video ini privat atau butuh login.") }
    if r.contains("unsupported url") || r.contains("no video formats") { return t("err.unsupported", "Situs ini tidak didukung atau tidak ada media yang bisa diunduh.") }
    if r.contains("no space") || r.contains("disk penuh") { return t("err.diskfull", "Disk penuh. Bebaskan ruang lalu coba lagi.") }
    if r.contains("timed out") || r.contains("network is unreachable") { return t("err.network", "Jaringan bermasalah. Periksa koneksi lalu coba lagi.") }
    if r.contains("not a bot") || r.contains("sign in to confirm") { return t("err.botcheck", "YouTube meminta verifikasi anti-bot. Tunggu beberapa saat lalu coba lagi, atau isi cookie login di Pengaturan → Jaringan.") }
    if r.contains("404") { return t("err.404", "File tidak ditemukan (404). Tautan mungkin kedaluwarsa.") }
    if r.contains("403") || r.contains("401") { return t("err.403", "Akses ditolak. Mungkin perlu login/cookie — isi bagian Lanjutan.") }
    return raw
}

// MARK: - Validasi input untuk binary eksternal

/// Terima hanya URL http/https yang benar-benar bisa di-parse. Menolak string
/// dengan karakter kontrol/CR-LF dan nilai yang diawali opsi (`--...`) karena
/// tidak akan memiliki scheme yang sah. Dipakai sebelum meletakkan URL sebagai
/// token argv terakhir (setelah `--`).
func validatedHTTPURLString(_ raw: String) throws -> String {
    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty,
          !t.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
          let comps = URLComponents(string: t),
          let scheme = comps.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          comps.host != nil,
          comps.url != nil else { throw EngineError.invalidURL }
    return t
}

/// Kunci header harus RFC 7230 token (tidak boleh spasi, `:`, CR/LF, dsb).
func isValidHTTPHeaderKey(_ key: String) -> Bool {
    guard !key.isEmpty else { return false }
    return key.unicodeScalars.allSatisfy { c in
        let v = c.value
        if (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) { return true }
        switch c {
        case "!", "#", "$", "%", "&", "'", "*", "+", "-", ".", "^", "_", "`", "|", "~": return true
        default: return false
        }
    }
}

/// Baris `--add-headers` untuk yt-dlp. Header dengan CR/LF atau kunci bukan
/// token dibuang — tidak pernah diteruskan ke binary.
func safeHeaderLines(_ headers: [String: String]) -> [String] {
    headers.compactMap { key, value in
        let k = key.trimmingCharacters(in: .whitespaces)
        // unicodeScalars penting: "\r\n" adalah satu Character di Swift.
        let clean = sanitizedHeaderValue(value)
        guard isValidHTTPHeaderKey(k) else { return nil }
        return "\(k): \(clean)"
    }
}

/// Nilai header untuk aria2: buang CR/LF (dan karakter kontrol lain) sehingga
/// tidak bisa menyisipkan baris header tambahan.
func sanitizedHeaderValue(_ value: String) -> String {
    String(String.UnicodeScalarView(value.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }))
}

/// Kunci header untuk aria2: token RFC atau buang.
func sanitizedHeaderKey(_ key: String) -> String? {
    let k = key.trimmingCharacters(in: .whitespaces)
    return isValidHTTPHeaderKey(k) ? k : nil
}

/// Kumpulan header HTTP dengan kunci yang selalu disimpan lowercase.
///
/// Nama header HTTP bersifat case-insensitive, tetapi `Dictionary` Swift tidak.
/// Tanpa kanonisasi ini `Cookie` dari ekstensi dan `cookie` dari Pengaturan
/// menjadi dua entri terpisah (duplikat kredensial) atau salah satu menimpa
/// yang lain. Semua akses lewat `get/set/contains` memakai kunci lowercase.
struct HTTPHeaderSet {
    private var storage: [String: String] = [:]

    init() {}
    init(_ headers: [String: String]) {
        for (key, value) in headers { set(key, value) }
    }

    var isEmpty: Bool { storage.isEmpty }
    /// Salinan dengan kunci lowercase (siap diteruskan ke mesin unduh).
    var dictionary: [String: String] { storage }

    func get(_ key: String) -> String? { storage[key.lowercased()] }
    func contains(_ key: String) -> Bool { storage[key.lowercased()] != nil }

    mutating func set(_ key: String, _ value: String) {
        storage[key.lowercased()] = value
    }

    mutating func remove(_ key: String) {
        storage.removeValue(forKey: key.lowercased())
    }

    /// Gabungkan header lain; kunci sudah dikanonkan sebelum digabung.
    mutating func merge(_ other: [String: String],
                        uniquingKeysWith combine: (String, String) -> String) {
        for (key, value) in other {
            let k = key.lowercased()
            storage[k] = storage[k].map { combine($0, value) } ?? value
        }
    }

    subscript(key: String) -> String? {
        get { get(key) }
        set {
            if let value = newValue { set(key, value) } else { remove(key) }
        }
    }
}

// MARK: - Verifikasi checksum & ruang disk

enum ChecksumAlgorithm: String, Codable, CaseIterable {
    case md5
    case sha256
}

/// Checksum yang diharapkan. Bisa ditulis `md5:abc…`, `sha256:abc…`,
/// atau hex polos (32 digit → MD5, 64 digit → SHA-256).
struct ExpectedChecksum: Codable, Hashable {
    var algorithm: ChecksumAlgorithm
    var hex: String

    /// Format nilai opsi `--checksum` aria2: `SHA-256=<hex>` / `MD5=<hex>`.
    var aria2Value: String {
        let name = algorithm == .sha256 ? "SHA-256" : "MD5"
        return "\(name)=\(hex.lowercased())"
    }

    static func parse(_ raw: String?) -> ExpectedChecksum? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let lower = text.lowercased()
        let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        var algorithm: ChecksumAlgorithm?
        var hex = text
        if lower.hasPrefix("sha256:") || lower.hasPrefix("sha-256:") {
            algorithm = .sha256
            hex = String(text.dropFirst(lower.hasPrefix("sha256:") ? 7 : 8))
        } else if lower.hasPrefix("md5:") {
            algorithm = .md5
            hex = String(text.dropFirst(4))
        } else {
            algorithm = text.count == 32 ? .md5 : (text.count == 64 ? .sha256 : nil)
        }
        guard let algo = algorithm,
              hex.count == (algo == .sha256 ? 64 : 32),
              hex.unicodeScalars.allSatisfy({ hexChars.contains($0) }) else { return nil }
        return ExpectedChecksum(algorithm: algo, hex: hex.lowercased())
    }
}

/// Hitung checksum file secara streaming (tanpa memuat seluruh file ke memori).
/// Versi throwing: kesalahan I/O tidak boleh disamarkan sebagai checksum file
/// yang valid (file yang terpotong akan terlihat "cocok" atau "tidak cocok"
/// secara palsu, dan valid download bisa terhapus).
func fileChecksumThrowing(path: String, algorithm: ChecksumAlgorithm) throws -> String {
    guard let handle = FileHandle(forReadingAtPath: path) else {
        throw POSIXError(POSIXErrorCode.EIO)
    }
    defer { try? handle.close() }
    switch algorithm {
    case .md5:
        var hash = Insecure.MD5()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    case .sha256:
        var hash = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Kompatibilitas: nil bila file tidak bisa dibaca/dibaca penuh.
/// Pemanggil yang peduli pada integritas sebaiknya memakai `fileChecksumThrowing`.
func fileChecksum(path: String, algorithm: ChecksumAlgorithm) -> String? {
    try? fileChecksumThrowing(path: path, algorithm: algorithm)
}

/// Ruang kosong (byte) pada volume tempat path berada.
/// `-1` = tidak diketahui (folder belum ada / volume tidak terbaca) supaya
/// pemanggil tidak salah menyimpulkan "disk penuh".
func availableDiskSpace(atPath path: String) -> Int64 {
    let url = URL(fileURLWithPath: path)
    guard let values = try? url.resourceValues(forKeys: [
        .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey
    ]) else { return -1 }
    if let important = values.volumeAvailableCapacityForImportantUsage { return Int64(important) }
    if let plain = values.volumeAvailableCapacity { return Int64(plain) }
    return -1
}

/// Murni: apakah ruang tersedia cukup untuk ukuran unduhan (plus 5% margin)?
/// Ruang yang tidak diketahui (`available < 0`) tidak memblokir unduhan —
/// biarkan mesin unduh yang melaporkan kegagalan sebenarnya.
func hasEnoughDiskSpace(available: Int64, required: Int64) -> Bool {
    guard required > 0 else { return true }
    guard available >= 0 else { return true }
    return available >= Int64(Double(required) * 1.05)
}

/// Skema URL yang didukung mesin unduh. aria2 yang dibundel mendukung
/// HTTP(S), FTP, dan SFTP (libssh2), jadi semua ini boleh masuk antrean.
let supportedDownloadSchemes: Set<String> = ["http", "https", "ftp", "sftp"]

// MARK: - Validasi resume (ETag / Last-Modified)

/// Hasil pemeriksaan sebelum melanjutkan file parsial.
enum ResumeDecision: Equatable {
    /// Aman dilanjutkan (validator sama, atau belum ada data parsial).
    case resume
    /// Harus mulai dari nol: server mengubah file atau tidak mendukung range.
    case restart(String)
    /// Tidak ada validator yang bisa dibandingkan. Lanjutkan, tapi beri tahu.
    case unknown
}

/// Normalisasi ETag: buang spasi dan tanda kutip; ETag lemah (`W/"…"`)
/// dianggap sama selama isi tag-nya sama.
func normalizedETag(_ raw: String?) -> String? {
    guard var t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
    if t.hasPrefix("W/") || t.hasPrefix("w/") { t.removeFirst(2) }
    t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    return t.isEmpty ? nil : t
}

/// Murni: putuskan resume/restart berdasarkan validator yang tersimpan saat
/// unduhan dimulai vs. respons server sekarang. `hasPartialData == false`
/// selalu `.resume` (tidak ada versi lama untuk dicampur).
func resumeDecision(storedETag: String?, storedLastModified: String?,
                    newETag: String?, newLastModified: String?,
                    acceptsRanges: Bool?, hasPartialData: Bool) -> ResumeDecision {
    guard hasPartialData else { return .resume }
    if acceptsRanges == false { return .restart("server tidak mendukung resume") }
    if let old = normalizedETag(storedETag), let new = normalizedETag(newETag) {
        return old == new ? .resume : .restart("ETag berubah")
    }
    if let old = storedLastModified?.trimmingCharacters(in: .whitespacesAndNewlines), !old.isEmpty,
       let new = newLastModified?.trimmingCharacters(in: .whitespacesAndNewlines), !new.isEmpty {
        return old == new ? .resume : .restart("Last-Modified berubah")
    }
    return .unknown
}

/// Murni: adaptasi segmentasi ke ukuran file. aria2 tidak memecah rentang
/// lebih kecil dari `2 × min-split-size`, jadi file kecil tidak perlu 16
/// koneksi. Target: tiap segmen minimal ~4 MiB, min-split 1–64 MiB.
func dynamicSegmentation(totalBytes: Int64, requested: Int) -> (segments: Int, minSplitSize: Int64) {
    let wanted = max(1, min(16, requested))
    let mib: Int64 = 1024 * 1024
    guard totalBytes > 0 else { return (wanted, mib) }
    let targetSegment: Int64 = 4 * mib
    let segments = max(1, min(wanted, Int(max(1, totalBytes / targetSegment))))
    let minSplit = max(mib, min(64 * mib, totalBytes / Int64(segments * 2)))
    return (segments, minSplit)
}

// MARK: - Peringatan nama file & stream

/// Ekstensi yang bisa dieksekusi/dipasang macOS.
let executableFileExtensions: Set<String> = [
    "exe", "app", "command", "sh", "bat", "cmd", "com", "cpl", "scr", "pif",
    "vb", "vbs", "js", "jse", "ws", "wsf", "wsh", "msi", "jar", "ps1", "pkg",
    "dmg", "workflow", "term", "scpt", "action", "mpkg"
]

/// Murni: nama file yang menyamarkan ekstensi berbahaya di balik ekstensi
/// "aman" (`invoice.pdf.exe`, `foto.jpg.app`) atau memakai kontrol bidi.
func deceptiveFileNameWarning(_ fileName: String) -> String? {
    if DownloadItem.containsBidiControl(fileName) { return "bidi" }
    let parts = fileName.lowercased().split(separator: ".").map(String.init)
    guard parts.count >= 3 else { return nil }
    let last = parts.last ?? ""
    guard executableFileExtensions.contains(last) else { return nil }
    return "double-extension:\(parts.dropLast().joined(separator: "."))"
}

/// Murni: URL manifest streaming (HLS/DASH) yang bisa diunduh tanpa DRM.
/// yt-dlp menangani HLS/DASH jauh lebih baik daripada mesin HTTP biasa.
func isStreamingManifestURL(_ raw: String) -> Bool {
    guard let comps = URLComponents(string: raw) else { return false }
    let path = comps.path.lowercased()
    if path.hasSuffix(".m3u8") || path.hasSuffix(".mpd") { return true }
    let query = (comps.query ?? "").lowercased()
    return query.contains("format=m3u8") || query.contains("format=dash")
        || query.contains("manifest=m3u8")
}

// MARK: - Metalink (mirror)

/// Satu entri `<file>` dari dokumen Metalink (v3 `meta4` atau v4).
struct MetalinkEntry: Equatable {
    var name: String
    var size: Int64?
    var urls: [String]
}

/// Parser Metalink minimal: kumpulkan `name`/`size`/`url` per elemen `file`.
/// Cukup untuk mirror unduhan langsung; `metaurl` (torrent) diabaikan.
enum MetalinkParser {
    static func parse(_ data: Data) -> [MetalinkEntry] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return [] }
        return delegate.entries
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var entries: [MetalinkEntry] = []
        private var currentName: String?
        private var currentSize: Int64?
        private var currentURLs: [String] = []
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            text = ""
            if elementName == "file" {
                currentName = attributeDict["name"]
                currentSize = nil
                currentURLs = []
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName {
            case "size":
                if currentName != nil, let n = Int64(value), n > 0 { currentSize = n }
            case "url":
                if currentName != nil,
                   let url = URL(string: value), let scheme = url.scheme?.lowercased(),
                   supportedDownloadSchemes.contains(scheme),
                   !value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
                    currentURLs.append(value)
                }
            case "file":
                if let name = currentName, !currentURLs.isEmpty {
                    entries.append(MetalinkEntry(name: name, size: currentSize, urls: currentURLs))
                }
                currentName = nil
                currentURLs = []
            default:
                break
            }
            text = ""
        }
    }
}
