import Foundation
import Darwin

/// Mesin HTTP/FTP/BitTorrent via satu binary `aria2c` yang dikendalikan JSON-RPC.
/// Alasan pilih aria2c: satu binary menangani multi-koneksi HTTP + torrent/magnet,
/// tanpa wrapper C++ (lihat rencana). aria2c dijalankan dengan --enable-rpc pada
/// port loopback acak + secret acak per sesi.
// State internal (`daemon`, port, secret, opsi gid) dilindungi NSLock;
// `inFlightTask` dilindungi `startLock`. Konformansi Sendable manual ini
// memungkinkan pemanggilan dari Task tanpa berpindah actor.
final class Aria2Engine: DownloadEngine, @unchecked Sendable {
    private let stateLock = NSLock()
    private let startLock = NSLock()
    private var rpcPort: Int = 0
    private var rpcSecret: String = ""
    private var daemon: Process?

    /// Single-flight startup: hanya satu task yang boleh menjalankan aria2c.
    private var inFlightTask: Task<Void, Error>?
    private var inFlightGeneration: UInt64 = 0

    /// Opsi per gid disimpan agar bisa diterapkan ulang saat magnet handoff.
    private let optionsLock = NSLock()
    private var optionsByGID: [String: [String: Any]] = [:]
    private var handoffApplied: Set<String> = []
    /// Handoff sedang dalam flight: cegah dua RPC paralel, tapi jangan tandai
    /// "selesai" sebelum RPC berhasil (transient failure harus bisa diulang).
    private var handoffInFlight: Set<String> = []

    /// Dipanggil sekali saat daemon yang sedang aktif mati. QueueManager
    /// memakainya untuk segera menandai engine Health = failed.
    var onDaemonTermination: ((Process) -> Void)?

    /// Sesi khusus RPC loopback: batas koneksi per host lebih tinggi (polling
    /// banyak gid sekaligus) dan tanpa cache, terpisah dari URLSession.shared
    /// yang dipakai probe/metadata jaringan.
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = 16
        cfg.timeoutIntervalForRequest = 30
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }()

    var isRunning: Bool {
        stateLock.withLock { daemon?.isRunning ?? false }
    }

    // MARK: - Daemon lifecycle

    func ensureRunning(settings: AppSettings) async throws {
        enum StartPlan {
            case running
            case wait(Task<Void, Error>)
            case start(Task<Void, Error>, UInt64)
        }
        // Semua keputusan diambil di dalam lock secara sinkron; tidak ada
        // await saat lock dipegang.
        let plan: StartPlan = startLock.withLock {
            // TOCTOU: `isRunning` dicek lagi SETELAH lock, sebelum task
            // startup dibuat — dua pemanggil tidak boleh menjalankan dua daemon.
            if isRunning { return .running }
            if let existing = inFlightTask { return .wait(existing) }
            let gen = inFlightGeneration + 1
            inFlightGeneration = gen
            let task = Task<Void, Error> { [weak self] in
                guard let self else { throw EngineError.launchFailed("Mesin aria2 tidak tersedia.") }
                try await self.startDaemon(settings: settings)
            }
            inFlightTask = task
            return .start(task, gen)
        }
        switch plan {
        case .running:
            return
        case .wait(let existing):
            try await existing.value
        case .start(let task, let gen):
            do {
                try await task.value
            } catch {
                clearInFlight(generation: gen)
                throw error
            }
            clearInFlight(generation: gen)
        }
    }

    private func clearInFlight(generation: UInt64) {
        startLock.lock()
        if inFlightGeneration == generation {
            inFlightTask = nil
            inFlightGeneration = 0
        }
        startLock.unlock()
    }

    /// Jalankan proses, tunggu RPC benar-benar menjawab, baru publikasikan
    /// `daemon`. Sebelum itu `isRunning` tetap false dan pemanggil lain tetap
    /// menunggu task yang sama (tidak ada dua daemon).
    private func startDaemon(settings: AppSettings) async throws {
        guard (1...65535).contains(settings.torrentPort) else {
            throw EngineError.launchFailed(NSLocalizedString("err.badTorrentPort", value: "Port torrent tidak valid (harus 1–65535).", comment: ""))
        }
        guard let aria2 = EngineProcessManager.shared.binaryPath(named: "aria2c") else {
            throw EngineError.binaryNotFound("aria2c")
        }
        guard let port = Self.freeLoopbackPort() else {
            throw EngineError.launchFailed("Tidak ada port loopback bebas untuk aria2.")
        }
        let secret = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let sessionDir = try supportDir()
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        var args = [
            "--enable-rpc",
            "--rpc-listen-all=false",
            "--rpc-listen-port=\(port)",
            "--rpc-secret=\(secret)",
            "--dir=\(sessionDir.path)",
            "--continue=true",
            "--max-concurrent-downloads=\(max(1, settings.maxConcurrentDownloads))",
            "--split=\(max(1, min(16, settings.segmentsPerDownload)))",
            "--max-connection-per-server=\(max(1, min(16, settings.segmentsPerDownload)))",
            "--min-split-size=1M",
            "--enable-dht=\(settings.torrentDHT ? "true" : "false")",
            "--enable-peer-exchange=\(settings.torrentPEX ? "true" : "false")",
            "--bt-force-encryption=\(settings.torrentEncryption ? "true" : "false")",
            "--listen-port=\(settings.torrentPort)",
            // aria2: --seed-ratio=0 berarti SEED SELAMANYA. Rasio 0 di UI
            // dimaksudkan "jangan seeding", jadi pakai --seed-time=0.
            settings.torrentSeedRatioLimit > 0
                ? "--seed-ratio=\(settings.torrentSeedRatioLimit)"
                : "--seed-time=0",
            "--max-overall-download-limit=\(settings.globalSpeedLimitKBps > 0 ? "\(settings.globalSpeedLimitKBps)K" : "0")",
            "--max-overall-upload-limit=\(settings.torrentUploadLimitKBps > 0 ? "\(settings.torrentUploadLimitKBps)K" : "0")",
            "--daemon=false",
            "--quiet=true",
            // Hasil unduhan yang selesai dibatasi agar memori aria2 tidak
            // tumbuh sepanjang sesi; Getto menghapus hasil terminal sendiri.
            "--max-download-result=100"
        ]
        // Proxy global untuk semua unduhan aria2 (cukup di level daemon).
        if settings.proxyEnabled {
            let addr = settings.proxyAddress.trimmingCharacters(in: .whitespacesAndNewlines)
            if !addr.isEmpty,
               !addr.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
                args.append("--all-proxy=\(addr)")
            }
        }
        let proc = try EngineProcessManager.shared.launch(executable: aria2, arguments: args, onLine: { line in
            Logger.log("aria2: \(line)")
        })
        // Mati mendadak (crash/kill) harus segera terlihat oleh UI. Handler
        // internal cleanup EngineProcessManager tetap dipanggil lewat wrapper.
        EngineProcessManager.shared.addTerminationHandler(to: proc) { [weak self] finished in
            guard let self else { return }
            let wasCurrent = self.stateLock.withLock { () -> Bool in
                let wasCurrent = self.daemon === finished
                if wasCurrent {
                    self.daemon = nil
                    self.rpcPort = 0
                    self.rpcSecret = ""
                }
                return wasCurrent
            }
            if wasCurrent { self.onDaemonTermination?(finished) }
        }
        // Tunggu RPC siap (poll getVersion, timeout 1 dtk × 25 ≈ 5 dtk).
        var isReady = false
        defer {
            if !isReady, proc.isRunning { proc.terminate() }
        }
        for _ in 0..<25 {
            if !proc.isRunning { break }
            do {
                _ = try await rpcVersion(port: port, secret: secret)
                isReady = true
                break
            } catch {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        guard isReady else {
            throw EngineError.launchFailed("aria2c tidak merespons JSON-RPC.")
        }
        let stillRunning = stateLock.withLock { () -> Bool in
            rpcPort = port
            rpcSecret = secret
            daemon = proc
            let stillRunning = proc.isRunning
            if !stillRunning {
                daemon = nil
                rpcPort = 0
                rpcSecret = ""
            }
            return stillRunning
        }
        guard stillRunning else {
            throw EngineError.launchFailed("aria2c berhenti tepat setelah siap.")
        }
    }

    func shutdown() {
        let p = stateLock.withLock { () -> Process? in
            let p = daemon
            daemon = nil
            return p
        }
        guard let p, p.isRunning else { return }
        // `aria2.shutdown` adalah jalur berhenti yang rapi (bukan SIGTERM).
        // Tunggu singkat; bila RPC tidak merespons, terminate sebagai fallback.
        // DispatchSemaphore bukan Sendable; bungkus karena penggunaannya
        // memang sinkron (satu penunggu, satu pemberi sinyal).
        let semaBox = UncheckedBox(DispatchSemaphore(value: 0))
        Task {
            _ = try? await self.rpc(method: "aria2.shutdown", params: [])
            semaBox.value.signal()
        }
        _ = semaBox.value.wait(timeout: .now() + 1.5)
        if p.isRunning { p.terminate() }
    }

    private func supportDir() throws -> URL {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw EngineError.launchFailed(NSLocalizedString("err.noAppSupport", value: "Direktori Application Support tidak ditemukan.", comment: ""))
        }
        return base.appendingPathComponent("Getto/downloads", isDirectory: true)
    }

    /// Minta kernel memilih port loopback yang sedang bebas (bind port 0),
    /// lalu lepaskan sebelum aria2 mengikatnya. Menghindari tebakan
    /// `6800 + random` yang bisa menabrak daemon/proses lain.
    private static func freeLoopbackPort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindResult = withUnsafeMutablePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }
        var bound = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &boundLen)
            }
        }
        guard nameResult == 0 else { return nil }
        let port = Int(UInt16(bigEndian: bound.sin_port))
        return (1...65535).contains(port) ? port : nil
    }

    private static func isPlausibleAria2Version(_ raw: String) -> Bool {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard (2...4).contains(parts.count),
              let major = Int(parts[0]), (1...9).contains(major) else { return false }
        return parts.dropFirst().allSatisfy { p in
            guard let n = Int(String(p)) else { return false }
            return (0...9999).contains(n)
        }
    }

    // MARK: - Opsi per gid (magnet handoff)

    private func storeOptions(_ options: [String: Any], for gid: String) {
        optionsLock.withLock { optionsByGID[gid] = options }
    }

    private func clearOptions(for gid: String) {
        optionsLock.withLock {
            optionsByGID.removeValue(forKey: gid)
            handoffApplied.remove(gid)
            handoffInFlight.remove(gid)
        }
    }

    private func updateSelectedFiles(_ indexes: [Int], for gid: String) {
        optionsLock.withLock {
            var opts = optionsByGID[gid] ?? [:]
            opts["select-file"] = indexes.map(String.init).joined(separator: ",")
            optionsByGID[gid] = opts
        }
    }

    /// aria2 memindahkan unduhan metadata magnet ke gid konten baru. Terapkan
    /// ulang opsi yang bisa diubah (termasuk select-file) ke gid tersebut.
    private func applyHandoffOptions(from previous: String, to gid: String) async {
        let saved: [String: Any]? = optionsLock.withLock {
            guard !handoffApplied.contains(gid), !handoffInFlight.contains(gid) else {
                return nil
            }
            let saved = optionsByGID[previous] ?? optionsByGID[gid] ?? [:]
            handoffInFlight.insert(gid)
            if optionsByGID[gid] == nil { optionsByGID[gid] = saved }
            return saved
        }
        guard let saved else { return }
        defer { optionsLock.withLock { _ = handoffInFlight.remove(gid) } }
        let mutable: Set<String> = ["select-file", "split", "max-connection-per-server",
                                    "min-split-size", "header", "max-download-limit",
                                    "max-upload-limit"]
        let filtered = saved.filter { mutable.contains($0.key) }
        guard !filtered.isEmpty else {
            optionsLock.withLock { _ = handoffApplied.insert(gid) }
            return
        }
        do {
            _ = try await rpc(method: "aria2.changeOption", params: [gid, filtered])
            // Tandai selesai HANYA setelah RPC berhasil. Transient failure
            // tidak boleh membuat select-file permanen terlewat.
            optionsLock.withLock {
                handoffApplied.insert(gid)
                // Gid metadata lama sudah selesai; jangan biarkan opsi/penandanya
                // menumpuk sepanjang sesi.
                if previous != gid {
                    optionsByGID.removeValue(forKey: previous)
                    handoffApplied.remove(previous)
                }
            }
        } catch {
            Logger.log("aria2: gagal terapkan opsi ke gid konten \(gid): \(error.localizedDescription)")
        }
    }

    // MARK: - DownloadEngine

    func add(urlString: String, fileName: String, destinationDirectory: String, segments: Int,
             headers: [String: String] = [:], checksum: ExpectedChecksum? = nil,
             minSplitSize: Int64 = 1024 * 1024, mirrors: [String] = []) async throws -> String {
        guard URL(string: urlString) != nil else { throw EngineError.invalidURL }
        let safe = DownloadItem.sanitizedFileName(fileName)
        var options: [String: Any] = [
            "dir": destinationDirectory,
            "out": safe,
            "split": "\(max(1, min(16, segments)))",
            "max-connection-per-server": "\(max(1, min(16, segments)))",
            "min-split-size": "\(max(1024 * 1024, minSplitSize))",
            "continue": "true"
        ]
        if let checksum { options["checksum"] = checksum.aria2Value }
        // Header kustom per unduhan (Cookie/Referer browser, auth).
        // Format aria2: array "Nama: nilai"; CR/LF dan kunci bukan token dibuang.
        let headerLines = headers.compactMap { key, value -> String? in
            guard let k = sanitizedHeaderKey(key) else { return nil }
            return "\(k): \(sanitizedHeaderValue(value))"
        }
        if !headerLines.isEmpty {
            options["header"] = headerLines
        }
        // Mirror Metalink: aria2 mencoba semua URI untuk file yang sama.
        // Validasi ulang di sini (bukan hanya di parser) agar tidak ada skema
        // aneh/kontrol yang lolos ke mesin.
        let safeMirrors = mirrors.filter { raw in
            guard let u = URL(string: raw), let scheme = u.scheme?.lowercased(),
                  supportedDownloadSchemes.contains(scheme) else { return false }
            return !raw.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        }
        let params: [Any] = [[urlString] + safeMirrors, options]
        let result = try await rpc(method: "aria2.addUri", params: params)
        guard let gid = result as? String else { throw EngineError.rpcFailed("addUri tanpa gid") }
        storeOptions(options, for: gid)
        return gid
    }

    /// Tambah torrent dari file .torrent lokal (base64) atau magnet link.
    /// - `paused`: tambah dalam keadaan jeda agar daftar file bisa dipilih dulu
    ///   sebelum unduhan dimulai (dipakai TorrentFilePickerSheet).
    /// - `downloadLimitKBps`: batas unduh torrent per item (0 = tanpa batas).
    func addTorrent(source: TorrentSource, destinationDirectory: String,
                    selectedIndexes: [Int]? = nil, paused: Bool = false,
                    downloadLimitKBps: Int = 0) async throws -> String {
        var options: [String: Any] = ["dir": destinationDirectory]
        if paused { options["pause"] = "true" }
        if downloadLimitKBps > 0 {
            options["max-download-limit"] = "\(downloadLimitKBps)K"
        }
        if let idx = selectedIndexes, !idx.isEmpty {
            options["select-file"] = idx.map(String.init).joined(separator: ",")
        }
        let params: [Any]
        switch source {
        case .magnet(let uri):
            params = [[uri], options]
            let result = try await rpc(method: "aria2.addUri", params: params)
            guard let gid = result as? String else { throw EngineError.rpcFailed("addUri magnet tanpa gid") }
            storeOptions(options, for: gid)
            return gid
        case .torrentFile(let url):
            // Baca di background: .torrent besar yang dibaca sinkron dari
            // MainActor bisa mem-blok UI.
            let data = try await Task.detached(priority: .utility) {
                try Data(contentsOf: url)
            }.value
            params = [data.base64EncodedString(), [] as [String], options]
            let result = try await rpc(method: "aria2.addTorrent", params: params)
            guard let gid = result as? String else { throw EngineError.rpcFailed("addTorrent tanpa gid") }
            storeOptions(options, for: gid)
            return gid
        }
    }

    func pause(engineId: String) async throws {
        _ = try await rpc(method: "aria2.pause", params: [engineId])
    }

    func resume(engineId: String) async throws {
        _ = try await rpc(method: "aria2.unpause", params: [engineId])
    }

    func cancel(engineId: String) async throws {
        do {
            _ = try await rpc(method: "aria2.remove", params: [engineId])
        } catch {
            _ = try? await rpc(method: "aria2.removeDownloadResult", params: [engineId])
            clearOptions(for: engineId)
            throw error
        }
        // Bersihkan entri hasil yang tersisa di aria2 setelah remove.
        _ = try? await rpc(method: "aria2.removeDownloadResult", params: [engineId])
        clearOptions(for: engineId)
    }

    static let statusKeys = ["gid", "status", "totalLength", "completedLength", "downloadSpeed",
                             "uploadSpeed", "eta", "numSeeders", "connections", "errorMessage",
                             "bittorrent", "followedBy", "files", "uploadLength", "downloadLength",
                             "seeder"]

    /// Parse satu objek `tellStatus` menjadi EngineStatus. Murni, dipakai jalur
    /// tunggal maupun batch (`system.multicall`).
    static func parseStatus(_ dict: [String: Any]) -> EngineStatus? {
        let total = Int64(dict["totalLength"] as? String ?? "0") ?? 0
        let done = Int64(dict["completedLength"] as? String ?? "0") ?? 0
        let speed = Int64(dict["downloadSpeed"] as? String ?? "0") ?? 0
        let up = Int64(dict["uploadSpeed"] as? String ?? "0") ?? 0
        let uploadLength = Int64(dict["uploadLength"] as? String ?? "0") ?? 0
        let downloadLength = Int64(dict["downloadLength"] as? String ?? "0") ?? 0
        let etaRaw = dict["eta"]
        let eta: Int64
        if let e = etaRaw as? String { eta = Int64(e) ?? 0 } else if let e = etaRaw as? Int { eta = Int64(e) } else { eta = 0 }
        let st = dict["status"] as? String ?? "active"
        let seeds = Int(dict["numSeeders"] as? String ?? "0") ?? 0
        let peers = Int(dict["connections"] as? String ?? "0") ?? 0
        let errMsg = dict["errorMessage"] as? String
        // Magnet: aria2 menandai unduhan metadata sebagai `complete` lalu
        // memindahkan isi ke gid baru — `followedBy` berisi gid tersebut.
        let follows = (dict["followedBy"] as? [Any])?.compactMap { $0 as? String }.first
        let paths = (dict["files"] as? [[String: Any]])?
            .compactMap { $0["path"] as? String } ?? []
        let mode = (dict["bittorrent"] as? [String: Any])?["mode"] as? String
        let seeder = (dict["seeder"] as? String ?? "false").lowercased() == "true"
        return EngineStatus(
            totalBytes: total, downloadedBytes: done, speedBytesPerSec: speed,
            etaSeconds: max(0, eta), numSeeds: seeds, numPeers: peers, uploadSpeed: up,
            isComplete: st == "complete",
            errorMessage: (errMsg?.isEmpty == false) ? errMsg : nil,
            followsGid: follows,
            filePaths: paths,
            isMultiFileTorrent: (mode == "multi"),
            isSeeder: seeder,
            uploadLength: uploadLength,
            downloadLength: downloadLength
        )
    }

    func status(engineId: String) async throws -> EngineStatus? {
        let result = try await rpc(method: "aria2.tellStatus", params: [engineId, Self.statusKeys])
        guard let dict = result as? [String: Any], let st = Self.parseStatus(dict) else { return nil }
        if let next = st.followsGid, next != engineId {
            await applyHandoffOptions(from: engineId, to: next)
        }
        return st
    }

    /// Ambil status banyak gid dalam SATU RPC (`system.multicall`). Ini
    /// menggantikan satu request per item tiap 0,5 detik. Entri yang gagal
    /// (fault) dilewati; pemanggil memakai fallback per item.
    func statusBatch(engineIds: [String]) async throws -> [String: EngineStatus] {
        guard !engineIds.isEmpty else { return [:] }
        let secret = stateLock.withLock { rpcSecret }
        guard !secret.isEmpty else { throw EngineError.rpcFailed("aria2 belum siap.") }
        let calls: [[String: Any]] = engineIds.map { gid in
            ["methodName": "aria2.tellStatus",
             "params": ["token:\(secret)", gid, Self.statusKeys] as [Any]]
        }
        let result = try await rpc(method: "system.multicall", params: [calls], useToken: false)
        guard let entries = result as? [Any] else { return [:] }
        var out: [String: EngineStatus] = [:]
        for (i, entry) in entries.enumerated() where i < engineIds.count {
            let gid = engineIds[i]
            // Setiap entri: [{"result": {...}}] atau {"fault": {...}}
            guard let list = entry as? [[String: Any]], let first = list.first,
                  let dict = first["result"] as? [String: Any],
                  let st = Self.parseStatus(dict) else { continue }
            out[gid] = st
            if let next = st.followsGid, next != gid {
                await applyHandoffOptions(from: gid, to: next)
            }
        }
        return out
    }

    /// Daftar file dalam torrent (untuk picker): butuh gid yang sudah ditambahkan (pause dulu).
    func torrentFiles(engineId: String) async throws -> [TorrentFileEntry] {
        let result = try await rpc(method: "aria2.getFiles", params: [engineId])
        guard let arr = result as? [[String: Any]] else { return [] }
        return arr.enumerated().map { (i, f) in
            TorrentFileEntry(
                index: Int(f["index"] as? String ?? "\(i + 1)") ?? (i + 1),
                path: f["path"] as? String ?? "file-\(i)",
                length: Int64(f["length"] as? String ?? "0") ?? 0,
                selected: (f["selected"] as? String ?? "true") == "true"
            )
        }
    }

    func setSelectedFiles(engineId: String, indexes: [Int]) async throws {
        _ = try await rpc(method: "aria2.changeOption", params: [engineId, ["select-file": indexes.map(String.init).joined(separator: ",")]])
        updateSelectedFiles(indexes, for: engineId)
    }

    /// Batas kecepatan per unduhan (0 = pakai batas global).
    func setSpeedLimit(engineId: String, kbps: Int) async throws {
        _ = try await rpc(method: "aria2.changeOption",
                          params: [engineId, ["max-download-limit": kbps > 0 ? "\(kbps)K" : "0"]])
    }

    /// Ubah batas unduhan bersamaan saat daemon berjalan (didukung
    /// `aria2.changeGlobalOption`). Saat hemat daya aktif, antrean Getto
    /// membatasi peluncuran, tetapi aria2 perlu nilai yang sama.
    func setMaxConcurrentDownloads(_ count: Int) async throws {
        _ = try await rpc(method: "aria2.changeGlobalOption",
                          params: [["max-concurrent-downloads": "\(max(1, count))"]])
    }

    /// Buang hasil unduhan terminal dari aria2 dan bersihkan opsi per gid.
    /// Tanpa ini daftar hasil dan `optionsByGID` tumbuh sepanjang sesi.
    func discard(engineId: String) async {
        _ = try? await rpc(method: "aria2.removeDownloadResult", params: [engineId])
        clearOptions(for: engineId)
    }

    /// Ubah batas kecepatan global (0 = tanpa batas). Dipakai slow mode (1 KB/s).
    func setGlobalSpeedLimit(kbps: Int) async throws {
        _ = try await rpc(method: "aria2.changeGlobalOption", params: [["max-overall-download-limit": kbps > 0 ? "\(kbps)K" : "0"]])
    }

    // MARK: - JSON-RPC

    /// `timeout` 1 dtk dipakai saat polling startup; RPC normal memakai 30 dtk.
    /// Balasan harus membawa id yang sama dengan permintaan — listener asing
    /// pada port yang ditebak tidak diterima sebagai aria2.
    private func rpc(method: String,
                     params: [Any],
                     timeout: TimeInterval = 30,
                     port portOverride: Int? = nil,
                     secret secretOverride: String? = nil,
                     useToken: Bool = true) async throws -> Any? {
        let (port, secret) = stateLock.withLock {
            (portOverride ?? rpcPort, secretOverride ?? rpcSecret)
        }
        guard port > 0 else { throw EngineError.rpcFailed("aria2 belum siap.") }
        guard let url = URL(string: "http://127.0.0.1:\(port)/jsonrpc") else {
            throw EngineError.rpcFailed("URL RPC tidak valid.")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let requestID = UUID().uuidString
        // CATATAN: aria2 MENOLAK semua method (termasuk aria2.getVersion)
        // dengan "Unauthorized" bila --rpc-secret aktif dan token tidak
        // dikirim. Jadi token selalu disertakan. Port dipilih sendiri oleh
        // kernel (freeLoopbackPort) dan identitas divalidasi dari balasan
        // (id request + versi + features), sehingga sekadar squatter lokal
        // tidak dianggap sebagai daemon kita.
        let rpcParams: [Any] = useToken ? ["token:\(secret)"] + params : params
        let body: [String: Any] = [
            "jsonrpc": "2.0", "id": requestID,
            "method": method,
            "params": rpcParams
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await data(for: req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw EngineError.rpcFailed("Respons RPC bukan objek JSON.")
            }
            guard (json["id"] as? String) == requestID else {
                throw EngineError.rpcFailed("ID respons RPC tidak cocok.")
            }
            if let err = json["error"] as? [String: Any] {
                throw EngineError.rpcFailed("\(err["message"] ?? err)")
            }
            return json["result"]
        } catch let e as EngineError {
            throw e
        } catch {
            throw EngineError.rpcFailed(error.localizedDescription)
        }
    }

    /// Kotak thread-safe untuk URLSessionDataTask agar Task yang dibatalkan
    /// (pause/cancel/shutdown) benar-benar menghentikan request RPC, bukan
    /// menunggu timeout 30 detik.
    private final class RPCDataTaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDataTask?
        private var cancelled = false

        func set(_ newTask: URLSessionDataTask) {
            lock.lock()
            let shouldCancel = cancelled
            if !shouldCancel { task = newTask }
            lock.unlock()
            if shouldCancel { newTask.cancel() }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let current = task
            task = nil
            lock.unlock()
            current?.cancel()
        }
    }

    /// `session.data(for:)` tidak membatalkan request saat Task induk
    /// dibatalkan; bungkus dataTask agar pembatalan diteruskan.
    private func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let box = RPCDataTaskBox()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Data, URLResponse), Error>) in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error { cont.resume(throwing: error); return }
                    guard let data, let response else {
                        cont.resume(throwing: URLError(.badServerResponse))
                        return
                    }
                    cont.resume(returning: (data, response))
                }
                box.set(task)
                task.resume()
            }
        }, onCancel: {
            box.cancel()
        })
    }

    private func rpcVersion(port: Int, secret: String) async throws -> String {
        // aria2 1.37 membalas `result.enabledFeatures`; kunci `features` tidak
        // pernah ada. Dulu pemeriksaan yang salah ini membuat balasan 200 yang
        // sah tetap dianggap gagal → "aria2c tidak merespons JSON-RPC" padahal
        // daemon sehat, sehingga semua unduhan HTTP/torrent tidak pernah jalan.
        guard let dict = try await rpc(method: "aria2.getVersion", params: [],
                                       timeout: 1.0, port: port, secret: secret,
                                       useToken: true) as? [String: Any],
              let version = dict["version"] as? String,
              (dict["features"] as? [Any])?.isEmpty == false
                  || (dict["enabledFeatures"] as? [Any]) != nil,
              Self.isPlausibleAria2Version(version) else {
            throw EngineError.rpcFailed("Respons getVersion tidak dikenali.")
        }
        return version
    }

    enum TorrentSource {
        case magnet(String)
        case torrentFile(URL)
    }
}
