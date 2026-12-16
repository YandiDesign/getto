import Foundation

/// Pembungkus yt-dlp + ffmpeg untuk unduh video/audio.
/// - Pratinjau: `yt-dlp --dump-json --no-playlist <url>`
/// - Unduh: format mapping dari MediaOptions + merge via ffmpeg yang dibundel.
final class MediaEngine {
    static let shared = MediaEngine()
    private init() {}

    /// Watchdog unduhan: yt-dlp yang macet tanpa output tidak boleh membiarkan
    /// Task/continuation/process bocor selamanya.
    static let idleTimeout: TimeInterval = 180          // 3 menit tanpa output
    static let maxRuntime: TimeInterval = 6 * 60 * 60  // batas absolut 6 jam

    var ytDlpURL: URL? { EngineProcessManager.shared.binaryPath(named: "yt-dlp") }
    var ffmpegURL: URL? { EngineProcessManager.shared.binaryPath(named: "ffmpeg") }

    // MARK: - Opsi bersama (keamanan argv)

    /// Header/cookie divalidasi dulu: kunci harus token RFC, nilai tidak boleh
    /// mengandung CR/LF. URL selalu divalidasi dan didahului `--` di semua
    /// call site agar tidak bisa dibaca yt-dlp sebagai opsi (mis. `--exec=`).
    private static func authArguments(headers: [String: String], cookiesFromBrowser: String) -> [String] {
        var args: [String] = []
        for line in safeHeaderLines(headers) {
            args += ["--add-headers", line]
        }
        let cookie = cookiesFromBrowser.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cookie.isEmpty,
           !cookie.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            args += ["--cookies-from-browser", cookie]
        }
        return args
    }

    /// Proxy diteruskan sebagai dua token argv terpisah; tolak karakter kontrol.
    private static func proxyArguments(_ proxy: String?) -> [String] {
        guard let p = proxy?.trimmingCharacters(in: .whitespacesAndNewlines),
              !p.isEmpty,
              !p.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return [] }
        return ["--proxy", p]
    }

    /// Ambil objek JSON terakhir yang benar-benar valid; baris log/progres
    /// lain diabaikan (yt-dlp kadang mencetak warning sebelum dump-json).
    private static func lastJSONObject(in text: String) -> [String: Any]? {
        for line in text.components(separatedBy: .newlines).reversed() {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.hasPrefix("{"), t.hasSuffix("}"),
                  let data = t.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            return obj
        }
        return nil
    }

    // MARK: - Pratinjau

    func fetchPreview(urlString: String,
                      headers: [String: String] = [:],
                      cookiesFromBrowser: String = "",
                      proxy: String? = nil) async throws -> MediaInfo {
        guard let ytDlp = ytDlpURL else { throw EngineError.binaryNotFound("yt-dlp") }
        let safeURL = try validatedHTTPURLString(urlString)
        let (out, code) = try await EngineProcessManager.shared.runOnce(
            executable: ytDlp,
            // Fail-fast: jangan retry berlama-lama untuk pratinjau sheet.
            arguments: ["--dump-json", "--no-playlist", "--no-warnings",
                        "--socket-timeout", "15", "--retries", "2", "--extractor-retries", "2"]
                + Self.authArguments(headers: headers, cookiesFromBrowser: cookiesFromBrowser)
                + Self.proxyArguments(proxy)
                + ["--", safeURL],
            timeout: 45
        )
        guard code == 0, let json = Self.lastJSONObject(in: out) else {
            throw EngineError.userFriendly(friendlyErrorMessage(out.isEmpty ? "Gagal membaca info video." : out))
        }
        return MediaInfo(
            videoId: json["id"] as? String ?? UUID().uuidString,
            title: json["title"] as? String ?? safeURL,
            channel: json["channel"] as? String ?? json["uploader"] as? String,
            durationSeconds: (json["duration"] as? Int).map(Int64.init) ?? (json["duration"] as? Double).map(Int64.init),
            thumbnailURL: json["thumbnail"] as? String,
            extractor: json["extractor"] as? String,
            webpageURL: json["webpage_url"] as? String ?? safeURL
        )
    }

    /// Daftar entri playlist/kanal (batasi 200 agar UI tetap ringan).
    /// `proxy` mengikuti Pengaturan bila tidak diberikan eksplisit.
    func fetchPlaylistEntries(urlString: String,
                              headers: [String: String] = [:],
                              cookiesFromBrowser: String = "",
                              proxy: String? = nil) async throws -> [MediaInfo] {
        guard let ytDlp = ytDlpURL else { throw EngineError.binaryNotFound("yt-dlp") }
        let safeURL = try validatedHTTPURLString(urlString)
        let settingsProxy: String? = await MainActor.run {
            let s = QueueManager.shared.settings
            return s.proxyEnabled ? s.proxyAddress : nil
        }
        let effectiveProxy = proxy ?? settingsProxy
        let (out, code) = try await EngineProcessManager.shared.runOnce(
            executable: ytDlp,
            arguments: ["--flat-playlist", "--dump-json", "--no-warnings"]
                + Self.authArguments(headers: headers, cookiesFromBrowser: cookiesFromBrowser)
                + Self.proxyArguments(effectiveProxy)
                + ["--", safeURL],
            timeout: 120
        )
        guard code == 0 else { throw EngineError.userFriendly(friendlyErrorMessage(out)) }
        var result: [MediaInfo] = []
        for line in out.components(separatedBy: .newlines) where line.hasPrefix("{") {
            guard let data = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            result.append(MediaInfo(
                videoId: json["id"] as? String ?? UUID().uuidString,
                title: json["title"] as? String ?? "(tanpa judul)",
                channel: json["channel"] as? String,
                durationSeconds: (json["duration"] as? Int).map(Int64.init),
                thumbnailURL: json["thumbnail"] as? String ?? json["thumbnails"] as? String,
                extractor: json["extractor"] as? String,
                webpageURL: json["url"] as? String ?? json["webpage_url"] as? String
            ))
            if result.count >= 200 { break }
        }
        return result
    }

    // MARK: - Unduh

    /// Jalankan unduhan; panggil `onProgress(terunduh, total, kecepatan, fase)` kumulatif
    /// selama berjalan (akumulasi antar segmen video+audio). Kembalikan URL file hasil.
    func download(
        urlString: String,
        options: MediaOptions,
        destinationDirectory: String,
        subtitleLangs: [String] = [],
        includeVideoIDInFilename: Bool = false,
        outputSuffix: String = "",
        limitRateKBps: Int? = nil,
        headers: [String: String] = [:],
        cookiesFromBrowser: String = "",
        proxy: String? = nil,
        processHandler: (@Sendable (Process) -> Void)? = nil,
        onProgress: @escaping @Sendable (_ downloaded: Int64, _ total: Int64, _ speed: Int64, _ phase: String) -> Void
    ) async throws -> URL {
        guard let ytDlp = ytDlpURL else { throw EngineError.binaryNotFound("yt-dlp") }
        let safeURL = try validatedHTTPURLString(urlString)
        var args: [String] = ["--no-playlist", "--no-warnings", "--newline", "--progress"]
        // Header kustom per unduhan (Cookie/Referer browser, auth) — sudah disanitasi.
        args += Self.authArguments(headers: headers, cookiesFromBrowser: cookiesFromBrowser)
        args += Self.proxyArguments(proxy)
        if options.audioOnly {
            args += ["--extract-audio", "--audio-format", options.audioFormat.rawValue]
        } else {
            let fmt = options.videoCodec == .h264 ? options.quality.h264Format : options.quality.ytDlpFormat
            args += ["--format", fmt,
                     "--merge-output-format", options.container.rawValue]
        }
        args += ["--embed-thumbnail", "--embed-metadata"]
        if !subtitleLangs.isEmpty {
            args += ["--sub-langs", subtitleLangs.joined(separator: ",")]
            args += options.embedSubtitle ? ["--embed-subs"] : ["--write-sub", "--sub-format", "srt"]
        }
        if let ffmpeg = ffmpegURL {
            args += ["--ffmpeg-location", ffmpeg.path]
        }
        // Slow mode: batasi ke 1 KB/s (pause semu untuk server yang tak bisa di-pause).
        if let limit = limitRateKBps, limit > 0 {
            args += ["--limit-rate", "\(limit)K"]
        }
        // Nama file: judul saja. "[id]" opsional agar nama tetap bersih.
        // `outputSuffix` dipakai saat URL yang sama diunduh lebih dari sekali:
        // tanpa pembeda, dua proses yt-dlp menulis `.part` yang sama dan merge
        // gagal ("Unable to rename file").
        let baseTemplate = includeVideoIDInFilename ? "%(title)s [%(id)s]" : "%(title)s"
        let nameTemplate = "\(baseTemplate)\(outputSuffix).%(ext)s"
        args += ["--output", (destinationDirectory as NSString).appendingPathComponent(nameTemplate)]
        // Path final hasil unduhan ini (bukan "file terbaru di folder").
        // PENTING: `--print` tanpa prefix WHEN=d_video membuat yt-dlp
        // menganggap ini "print only" dan MASUK MODE SIMULASI — tidak ada
        // unduhan sama sekali, hanya mencetak "NA". Prefix `after_move:`
        // wajib agar print terjadi setelah proses selesai DAN simulasi mati.
        // WHEN=after_move mencetak path SETELAH merge/rename selesai. Field di
        // dalam template harus `%(filepath)s`; menulis `%(after_move:filepath)s`
        // membuat yt-dlp mencetak "NA" sehingga nama hasil tidak pernah akurat.
        args += ["--print", "after_move:GETTO_FINAL_PATH=%(filepath)s"]
        // Progres terstruktur: README yt-dlp menyarankan --progress-template
        // alih-alih mem-parse stdout human-readable (format bisa berubah/locale).
        args += ["--progress-template",
                 "download:GETTO_PROGRESS=%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s"]
        args += ["--no-simulate"]
        // URL selalu terakhir, setelah `--`, dan sudah tervalidasi.
        args += ["--", safeURL]

        return try await withCheckedThrowingContinuation { cont in
            let once = OnceGuard()
            do {
                // State diakses dari callback pipe background DAN termination
                // handler. Semua akses lewat snapshot/mutate yang dilindungi lock
                // (class mutable biasa berisiko torn read pada array/string).
                final class ProgressState {
                    struct Snapshot {
                        var base: Int64 = 0
                        var total: Int64 = 0
                        var errors: [String] = []
                        var printedPath: String?
                        var destinationPath: String?
                    }
                    private let lock = NSLock()
                    private var storage = Snapshot()
                    func snapshot() -> Snapshot {
                        lock.lock(); defer { lock.unlock() }
                        return storage
                    }
                    func mutate(_ body: (inout Snapshot) -> Void) {
                        lock.lock(); defer { lock.unlock() }
                        body(&storage)
                    }
                }
                let state = ProgressState()
                func resultFileURL(from path: String) -> URL? {
                    if path.hasPrefix("file://"), let u = URL(string: path) { return u }
                    guard path.hasPrefix("/") || path.hasPrefix("~") else { return nil }
                    return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                }
                func exactResultFile() -> URL? {
                    let s = state.snapshot()
                    let fm = FileManager.default
                    // --print after_move:filepath adalah sumber kebenaran.
                    if let p = s.printedPath, let u = resultFileURL(from: p), fm.fileExists(atPath: u.path) {
                        return u
                    }
                    // Kalau yt-dlp mencetak path yang BENAR-BENAR valid tapi
                    // filenya hilang, jangan ambil file unduhan lain di folder
                    // yang sama. Nilai sampah seperti "NA" (dari simulate)
                    // tidak boleh memblokir fallback ke file asli.
                    if let p = s.printedPath, resultFileURL(from: p) != nil { return nil }
                    let tempExts: Set<String> = ["part", "ytdl", "temp", "tmp"]
                    if let p = s.destinationPath, let u = resultFileURL(from: p),
                       !tempExts.contains(u.pathExtension.lowercased()),
                       fm.fileExists(atPath: u.path) { return u }
                    // Fallback hanya bila tidak ada path final yang tercetak.
                    return MediaEngine.newestFile(in: destinationDirectory)
                }
                func report(_ pct: Double, _ speed: Int64, _ phase: String) {
                    let s = state.snapshot()
                    let grand = s.base + s.total
                    let done = s.base + Int64(pct * Double(max(s.total, 0)))
                    onProgress(done, grand, speed, phase)
                }
                let proc = try EngineProcessManager.shared.launch(
                    executable: ytDlp, arguments: args,
                    idleTimeout: Self.idleTimeout, maxRuntime: Self.maxRuntime,
                    onStall: { reason in
                        once.fire { cont.resume(throwing: EngineError.userFriendly(reason)) }
                    }
                ) { line in
                    let ph = { (key: String, fallback: String) in NSLocalizedString(key, value: fallback, comment: "") }
                    // Path final dari --print after_move:filepath.
                    let marker = "GETTO_FINAL_PATH="
                    if line.hasPrefix(marker) {
                        let p = String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !p.isEmpty { state.mutate { $0.printedPath = p } }
                    }
                    if line.contains("[download] Destination:") {
                        if let r = line.range(of: "Destination: ") {
                            let p = String(line[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !p.isEmpty { state.mutate { $0.destinationPath = p } }
                        }
                        // Segmen baru (video, lalu audio): kunci total segmen lama sebagai basis.
                        state.mutate {
                            if $0.total > 0 { $0.base += $0.total }
                            $0.total = 0
                        }
                    }
                    // Progres terstruktur dari --progress-template.
                    let progressMarker = "GETTO_PROGRESS="
                    if let markerRange = line.range(of: progressMarker) {
                        let parts = String(line[markerRange.upperBound...])
                            .split(separator: "|", omittingEmptySubsequences: false)
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        let downloaded = Self.progressNumber(parts.first) ?? 0
                        var total = parts.count > 1 ? Self.progressNumber(parts[1]) : nil
                        if total == nil || total == 0, parts.count > 2 { total = Self.progressNumber(parts[2]) }
                        let speed = parts.count > 3 ? (Self.progressNumber(parts[3]) ?? 0) : 0
                        if let total, total > 0 { state.mutate { $0.total = total } }
                        let snapshot = state.snapshot()
                        let grandTotal = snapshot.base + (total ?? snapshot.total)
                        onProgress(snapshot.base + downloaded, grandTotal, speed,
                                   ph("phase.downloading", "Mengunduh"))
                    // Contoh: "[download]  42.1% of ~10.5MiB at 2.1MiB/s ETA 00:03"
                    } else if line.contains("[download]") && line.contains("%") {
                        let total = MediaEngine.parseTotalBytes(line: line)
                        if total > 0 { state.mutate { $0.total = total } }
                        report(MediaEngine.parseProgress(line: line), MediaEngine.parseSpeed(line: line), ph("phase.downloading", "Mengunduh"))
                    } else if line.contains("[Merger]") || line.contains("[Merge]") {
                        report(1.0, 0, ph("phase.merging", "Menggabungkan"))
                    } else if line.contains("[ExtractAudio]") {
                        report(1.0, 0, ph("phase.converting", "Mengonversi audio"))
                    } else if line.contains("[EmbedSubtitle]") || line.contains("[EmbedThumbnail]") || line.contains("[Metadata]") {
                        report(1.0, 0, ph("phase.meta", "Menyematkan metadata"))
                    }
                    if line.hasPrefix("ERROR:") {
                        state.mutate {
                            $0.errors.append(line)
                            if $0.errors.count > 8 { $0.errors.removeFirst() }
                        }
                    }
                    Logger.log("yt-dlp: \(line)")
                }
                // Daftarkan proses agar pause/cancel bisa menghentikannya.
                processHandler?(proc)
                // Pakai addTerminationHandler agar cleanup internal EngineProcessManager tetap jalan.
                EngineProcessManager.shared.addTerminationHandler(to: proc) { p in
                    once.fire {
                        if p.terminationStatus == 0 {
                            if let file = exactResultFile() {
                                let s = state.snapshot()
                                let grand = s.base + s.total
                                onProgress(grand, grand, 0, NSLocalizedString("phase.done", value: "Selesai", comment: ""))
                                cont.resume(returning: file)
                            } else {
                                cont.resume(throwing: EngineError.userFriendly(NSLocalizedString("err.noFile", value: "Unduhan selesai tetapi file hasil tidak ditemukan.", comment: "")))
                            }
                        } else {
                            let tail = state.snapshot().errors.suffix(3).joined(separator: "\n")
                            let msg = tail.isEmpty
                                ? NSLocalizedString("err.videoFail", value: "Unduhan video gagal. Coba kualitas lain atau perbarui mesin yt-dlp.", comment: "")
                                : tail
                            cont.resume(throwing: EngineError.userFriendly(friendlyErrorMessage(msg)))
                        }
                    }
                }
            } catch {
                once.fire { cont.resume(throwing: error) }
            }
        }
    }

    /// Perbarui yt-dlp ke rilis terbaru tanpa update aplikasi.
    func updateEngine() async throws -> String {
        guard let ytDlp = ytDlpURL else { throw EngineError.binaryNotFound("yt-dlp") }
        let (out, code) = try await EngineProcessManager.shared.runOnce(executable: ytDlp, arguments: ["-U"], timeout: 180)
        guard code == 0 else { throw EngineError.userFriendly(friendlyErrorMessage(out)) }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Helpers

    private static func parseProgress(line: String) -> Double {
        // cari token "...% "
        for token in line.components(separatedBy: .whitespaces) where token.hasSuffix("%") {
            if let v = Double(token.dropLast()) { return min(1.0, max(0, v / 100.0)) }
        }
        return 0
    }

    private static func firstToken(_ s: String) -> String {
        // components(separatedBy:) menghasilkan token kosong untuk spasi ganda ("of   14.59MiB")
        s.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
    }

    /// Parse token ukuran menjadi byte. Menerima `10.5MiB`, `1,5 MiB`,
    /// `800 KB/s`, `512B/s`, `1.2GiB`, dan variasi huruf/spasi lokal.
    private static func byteCount(from rawToken: String) -> Int64? {
        var token = rawToken
            .replacingOccurrences(of: "~", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.lowercased() != "unknown" else { return nil }
        // Koma dipakai sebagai desimal di banyak locale ("10,5MiB").
        token = token.replacingOccurrences(of: ",", with: ".")
        let digits = token.filter { "0123456789.".contains($0) }
        guard var num = Double(digits), num.isFinite, num > 0 else { return nil }
        let lower = token.lowercased()
        let multiplier: Double
        if lower.contains("gib") || lower.contains("gb") { multiplier = 1024 * 1024 * 1024 }
        else if lower.contains("mib") || lower.contains("mb") { multiplier = 1024 * 1024 }
        else if lower.contains("kib") || lower.contains("kb") { multiplier = 1024 }
        else { multiplier = 1 } // B/s, octets/s, atau angka polos
        num *= multiplier
        guard num <= Double(Int64.max) else { return nil }
        return Int64(num)
    }

    /// Ambil total ukuran dari baris progres: "[download] 42.1% of ~10.5MiB at ..." -> bytes.
    /// Kembalikan 0 bila tak diketahui ("of Unknown").
    private static func parseTotalBytes(line: String) -> Int64 {
        guard let ofRange = line.range(of: " of ") else { return 0 }
        let after = String(line[ofRange.upperBound...])
        let token = firstToken(after)
        return byteCount(from: token) ?? 0
    }

    /// yt-dlp mengirim kecepatan dan estimasi ukuran sebagai pecahan byte.
    static func progressNumber(_ raw: String?) -> Int64? {
        guard let raw else { return nil }
        if let bytes = Int64(raw) { return bytes >= 0 ? bytes : nil }
        guard let value = Double(raw), value >= 0, value.isFinite else { return nil }
        return Int64(exactly: value.rounded(.towardZero))
    }

    private static func parseSpeed(line: String) -> Int64 {
        // "at 2.10MiB/s" -> bytes/s. Cari token ber-"/s" lebih dulu agar
        // satuan `KB/s`, `B/s`, dan variasi lokal tetap terbaca.
        let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if let idx = tokens.firstIndex(where: { $0.contains("/s") }) {
            for token in tokens[idx...] {
                if let n = byteCount(from: token) { return n }
            }
        }
        guard let atRange = line.range(of: "at ") else { return 0 }
        return byteCount(from: firstToken(String(line[atRange.upperBound...]))) ?? 0
    }

    private static func newestFile(in dir: String) -> URL? {
        let url = URL(fileURLWithPath: dir)
        let all = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        // Abaikan file sementara/thumbnail/subtitle; utamakan hasil media final.
        let tempExts: Set<String> = ["part", "ytdl", "temp", "tmp"]
        let mediaExts: Set<String> = ["mp4", "mkv", "webm", "mov", "avi", "mp3", "m4a", "opus", "flac", "wav", "ogg", "aac"]
        let thumbExts: Set<String> = ["webp", "jpg", "jpeg", "png"]
        let subExts: Set<String> = ["srt", "vtt", "ass", "lrc"]
        let usable = all.filter { tempExts.contains($0.pathExtension.lowercased()) == false }
        guard !usable.isEmpty else { return nil }
        let preferred = usable.filter {
            let e = $0.pathExtension.lowercased()
            return mediaExts.contains(e) && thumbExts.contains(e) == false && subExts.contains(e) == false
        }
        let pool = preferred.isEmpty ? usable : preferred
        return pool.sorted(by: {
            let d1 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            let d2 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            return d1 > d2
        }).first
    }
}
