import Foundation

struct AppSettings: Codable {
    // Umum
    var downloadDirectory: String = (NSSearchPathForDirectoriesInDomains(.downloadsDirectory, .userDomainMask, true).first ?? NSHomeDirectory() + "/Downloads")
    var launchAtLoginNote: Bool = false
    /// Jalankan Getto otomatis saat login (SMAppService, macOS 13+).
    var launchAtLogin: Bool = false
    /// Buka tautan magnet/`.torrent` dari aplikasi lain (diterapkan di handler URL).
    var handleMagnetLinksEnabled: Bool = true
    var handleTorrentFilesEnabled: Bool = true
    /// Proxy opsional untuk aria2 & yt-dlp, cth. `http://127.0.0.1:7890`
    /// atau `socks5://127.0.0.1:1080`. Kosong = langsung.
    var proxyEnabled: Bool = false
    var proxyAddress: String = ""
    var showFirstRunNotice: Bool = true
    /// Skala antarmuka (0.9–1.5). Mengubah ukuran font & kontrol, bukan
    /// `scaleEffect` — jadi teks tetap dirender tajam oleh Core Text.
    var uiScale: Double = 1.0
    /// Aksi pasca unduhan selesai.
    var autoOpenCompleted: Bool = false
    var autoUnarchiveCompleted: Bool = false
    var organizeByCategory: Bool = false
    var notifyCompleted: Bool = true
    var notifyFailed: Bool = true
    var slowMode: Bool = false
    /// Matikan komputer 60 detik setelah semua unduhan selesai.
    var shutdownWhenDone: Bool = false
    /// Tidurkan komputer 60 detik setelah semua unduhan selesai.
    var sleepWhenDone: Bool = false
    /// Nama Shortcut yang dijalankan setelah unduhan selesai (kosong = mati).
    var postRunShortcut: String = ""
    /// Mode privat: item selesai tidak diarsipkan ke Riwayat.
    var incognitoMode: Bool = false
    /// Beri tag Finder (kategori + "Getto") pada file selesai.
    var applyFinderTags: Bool = false
    /// Hemat daya otomatis saat baterai lemah / hotspot: kurangi unduhan bersamaan.
    var powerSaverEnabled: Bool = true
    /// Validasi ETag/Last-Modified sebelum melanjutkan file parsial.
    var validateResume: Bool = true
    /// Aturan folder per domain: host → nama subfolder di folder unduhan.
    /// Contoh: `["github.com": "Developer", "youtube.com": "Video"]`.
    var domainFolderRules: [String: String] = [:]
    /// Ambil cookie langsung dari browser untuk video (yt-dlp
    /// --cookies-from-browser). "" = mati. Cth: "chrome".
    /// Berguna untuk link yang ditempel manual (tanpa lewat ekstensi).
    var cookiesFromBrowser: String = ""
    // Unduhan
    var maxConcurrentDownloads: Int = 3
    /// Pakai engine URLSession (HTTP/2–3) untuk unduhan HTTP(S) alih-alih aria2.
    var useURLSessionEngine: Bool = false
    var segmentsPerDownload: Int = 8
    var globalSpeedLimitKBps: Int = 0 // 0 = tanpa batas
    /// Jadwal batas kecepatan berbasis jam (mendukung rentang lintas tengah malam).
    var bandwidthScheduleEnabled: Bool = false
    var bandwidthStartHour: Int = 23
    var bandwidthEndHour: Int = 7
    var scheduledSpeedLimitKBps: Int = 0
    var duplicateBehavior: String = "rename" // overwrite | rename | skip
    /// Percobaan ulang otomatis untuk unduhan yang gagal karena jaringan.
    var maxRetryAttempts: Int = 2
    /// Percobaan ulang saat mesin aria2 gagal dinyalakan (backoff 1,2,4… dtk).
    var maxEngineRetryAttempts: Int = 3
    // Video
    var defaultQuality: MediaQuality = .best
    var defaultContainer: MediaVideoContainer = .mp4
    var defaultVideoCodec: MediaVideoCodec = .auto
    var defaultAudioFormat: MediaAudioFormat = .mp3
    var defaultAudioOnly: Bool = false
    var defaultSubtitleLangs: [String] = []
    var defaultEmbedSubtitle: Bool = false
    /// Tambahkan "[videoID]" di akhir nama file video. Default mati agar nama
    /// file bersih (hanya judul). Nyalakan bila butuh pembeda unik.
    var includeVideoIDInFilename: Bool = false
    /// Template nama file. Placeholder: {filename}, {title}, {site}, {date},
    /// {quality}, {id}. Kosong = nama asli dari server/judul video.
    var filenameTemplate: String = ""
    // Torrent
    var torrentPort: Int = 6881
    var torrentDownloadLimitKBps: Int = 0
    var torrentUploadLimitKBps: Int = 0
    var torrentDHT: Bool = true
    var torrentPEX: Bool = true
    var torrentEncryption: Bool = true
    var torrentSeedRatioLimit: Double = 1.0
    // Jaringan
    var customHeaders: [String: String] = [:]
    var cookies: String = ""
    var httpUsername: String = ""
    var httpPassword: String = ""

    static var `default`: AppSettings { AppSettings() }

    // Decoding toleran: settings lama yang belum punya field baru tetap terbaca
    // (field hilang → nilai default), bukan gagal total.
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings.default
        downloadDirectory = try c.decodeIfPresent(String.self, forKey: .downloadDirectory) ?? d.downloadDirectory
        launchAtLoginNote = try c.decodeIfPresent(Bool.self, forKey: .launchAtLoginNote) ?? d.launchAtLoginNote
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        handleMagnetLinksEnabled = try c.decodeIfPresent(Bool.self, forKey: .handleMagnetLinksEnabled) ?? d.handleMagnetLinksEnabled
        handleTorrentFilesEnabled = try c.decodeIfPresent(Bool.self, forKey: .handleTorrentFilesEnabled) ?? d.handleTorrentFilesEnabled
        proxyEnabled = try c.decodeIfPresent(Bool.self, forKey: .proxyEnabled) ?? d.proxyEnabled
        proxyAddress = try c.decodeIfPresent(String.self, forKey: .proxyAddress) ?? d.proxyAddress
        showFirstRunNotice = try c.decodeIfPresent(Bool.self, forKey: .showFirstRunNotice) ?? d.showFirstRunNotice
        uiScale = try c.decodeIfPresent(Double.self, forKey: .uiScale) ?? d.uiScale
        autoOpenCompleted = try c.decodeIfPresent(Bool.self, forKey: .autoOpenCompleted) ?? d.autoOpenCompleted
        autoUnarchiveCompleted = try c.decodeIfPresent(Bool.self, forKey: .autoUnarchiveCompleted) ?? d.autoUnarchiveCompleted
        organizeByCategory = try c.decodeIfPresent(Bool.self, forKey: .organizeByCategory) ?? d.organizeByCategory
        notifyCompleted = try c.decodeIfPresent(Bool.self, forKey: .notifyCompleted) ?? d.notifyCompleted
        notifyFailed = try c.decodeIfPresent(Bool.self, forKey: .notifyFailed) ?? d.notifyFailed
        slowMode = try c.decodeIfPresent(Bool.self, forKey: .slowMode) ?? d.slowMode
        shutdownWhenDone = try c.decodeIfPresent(Bool.self, forKey: .shutdownWhenDone) ?? d.shutdownWhenDone
        sleepWhenDone = try c.decodeIfPresent(Bool.self, forKey: .sleepWhenDone) ?? d.sleepWhenDone
        postRunShortcut = try c.decodeIfPresent(String.self, forKey: .postRunShortcut) ?? d.postRunShortcut
        incognitoMode = try c.decodeIfPresent(Bool.self, forKey: .incognitoMode) ?? d.incognitoMode
        applyFinderTags = try c.decodeIfPresent(Bool.self, forKey: .applyFinderTags) ?? d.applyFinderTags
        powerSaverEnabled = try c.decodeIfPresent(Bool.self, forKey: .powerSaverEnabled) ?? d.powerSaverEnabled
        validateResume = try c.decodeIfPresent(Bool.self, forKey: .validateResume) ?? d.validateResume
        domainFolderRules = try c.decodeIfPresent([String: String].self, forKey: .domainFolderRules) ?? d.domainFolderRules
        cookiesFromBrowser = try c.decodeIfPresent(String.self, forKey: .cookiesFromBrowser) ?? d.cookiesFromBrowser
        maxConcurrentDownloads = try c.decodeIfPresent(Int.self, forKey: .maxConcurrentDownloads) ?? d.maxConcurrentDownloads
        useURLSessionEngine = try c.decodeIfPresent(Bool.self, forKey: .useURLSessionEngine) ?? d.useURLSessionEngine
        segmentsPerDownload = try c.decodeIfPresent(Int.self, forKey: .segmentsPerDownload) ?? d.segmentsPerDownload
        globalSpeedLimitKBps = try c.decodeIfPresent(Int.self, forKey: .globalSpeedLimitKBps) ?? d.globalSpeedLimitKBps
        bandwidthScheduleEnabled = try c.decodeIfPresent(Bool.self, forKey: .bandwidthScheduleEnabled) ?? d.bandwidthScheduleEnabled
        bandwidthStartHour = try c.decodeIfPresent(Int.self, forKey: .bandwidthStartHour) ?? d.bandwidthStartHour
        bandwidthEndHour = try c.decodeIfPresent(Int.self, forKey: .bandwidthEndHour) ?? d.bandwidthEndHour
        scheduledSpeedLimitKBps = try c.decodeIfPresent(Int.self, forKey: .scheduledSpeedLimitKBps) ?? d.scheduledSpeedLimitKBps
        duplicateBehavior = try c.decodeIfPresent(String.self, forKey: .duplicateBehavior) ?? d.duplicateBehavior
        maxRetryAttempts = try c.decodeIfPresent(Int.self, forKey: .maxRetryAttempts) ?? d.maxRetryAttempts
        maxEngineRetryAttempts = try c.decodeIfPresent(Int.self, forKey: .maxEngineRetryAttempts) ?? d.maxEngineRetryAttempts
        defaultQuality = try c.decodeIfPresent(MediaQuality.self, forKey: .defaultQuality) ?? d.defaultQuality
        defaultContainer = try c.decodeIfPresent(MediaVideoContainer.self, forKey: .defaultContainer) ?? d.defaultContainer
        defaultVideoCodec = try c.decodeIfPresent(MediaVideoCodec.self, forKey: .defaultVideoCodec) ?? d.defaultVideoCodec
        defaultAudioFormat = try c.decodeIfPresent(MediaAudioFormat.self, forKey: .defaultAudioFormat) ?? d.defaultAudioFormat
        defaultAudioOnly = try c.decodeIfPresent(Bool.self, forKey: .defaultAudioOnly) ?? d.defaultAudioOnly
        defaultSubtitleLangs = try c.decodeIfPresent([String].self, forKey: .defaultSubtitleLangs) ?? d.defaultSubtitleLangs
        defaultEmbedSubtitle = try c.decodeIfPresent(Bool.self, forKey: .defaultEmbedSubtitle) ?? d.defaultEmbedSubtitle
        includeVideoIDInFilename = try c.decodeIfPresent(Bool.self, forKey: .includeVideoIDInFilename) ?? d.includeVideoIDInFilename
        filenameTemplate = try c.decodeIfPresent(String.self, forKey: .filenameTemplate) ?? d.filenameTemplate
        torrentPort = try c.decodeIfPresent(Int.self, forKey: .torrentPort) ?? d.torrentPort
        torrentDownloadLimitKBps = try c.decodeIfPresent(Int.self, forKey: .torrentDownloadLimitKBps) ?? d.torrentDownloadLimitKBps
        torrentUploadLimitKBps = try c.decodeIfPresent(Int.self, forKey: .torrentUploadLimitKBps) ?? d.torrentUploadLimitKBps
        torrentDHT = try c.decodeIfPresent(Bool.self, forKey: .torrentDHT) ?? d.torrentDHT
        torrentPEX = try c.decodeIfPresent(Bool.self, forKey: .torrentPEX) ?? d.torrentPEX
        torrentEncryption = try c.decodeIfPresent(Bool.self, forKey: .torrentEncryption) ?? d.torrentEncryption
        torrentSeedRatioLimit = try c.decodeIfPresent(Double.self, forKey: .torrentSeedRatioLimit) ?? d.torrentSeedRatioLimit
        customHeaders = try c.decodeIfPresent([String: String].self, forKey: .customHeaders) ?? d.customHeaders
        cookies = try c.decodeIfPresent(String.self, forKey: .cookies) ?? d.cookies
        httpUsername = try c.decodeIfPresent(String.self, forKey: .httpUsername) ?? d.httpUsername
        httpPassword = try c.decodeIfPresent(String.self, forKey: .httpPassword) ?? d.httpPassword
    }
}
