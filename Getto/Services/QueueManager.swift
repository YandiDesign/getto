import AppKit
import Foundation
import Combine
import Network
import Security
import IOKit.ps
import WidgetKit

/// Jalankan blok di actor yang sama tanpa melintasi batas async. Dipakai
/// di dalam class @MainActor supaya `inout` akses ke `items` tidak melewati
/// suspend point (Swift 5.8 menolaknya lewat `MainActor.run`).
@inline(__always)
private func mainRun<T>(_ body: () -> T) -> T { body() }

/// Penghenti sementara update UI antrean (dipakai saat drag reorder).
/// Sengaja BUKAN ObservableObject dan tanpa @Published: mengubah nilai di sini
/// tidak boleh memicu render SwiftUI, kalau tidak drag justru tersendat.
final class UiFreeze: @unchecked Sendable {
    // Semua state dilindungi `lock`.
    static let shared = UiFreeze()
    private let lock = NSLock()
    private var _frozen = false
    private var generation = 0

    var isFrozen: Bool {
        lock.lock(); defer { lock.unlock() }
        return _frozen
    }

    func begin() {
        lock.lock()
        _frozen = true
        generation += 1
        let gen = generation
        lock.unlock()
        // Pengaman: bila mouse-up tidak diterima (drag keluar aplikasi),
        // jangan biarkan UI beku selamanya.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            if self.generation == gen { self._frozen = false }
            self.lock.unlock()
        }
    }

    func end() {
        lock.lock()
        generation += 1
        _frozen = false
        lock.unlock()
    }
}

/// `contentView` menggantikan seluruh ikon Dock, jadi gambar ikon dan bar bersama.
final class DockProgressView: NSView {
    var fraction = 0.0

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage.draw(in: bounds)
        let track = NSRect(x: bounds.width * 0.1, y: bounds.height * 0.08,
                           width: bounds.width * 0.8, height: bounds.height * 0.1)
        let radius = track.height / 2
        let path = NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius)
        NSColor.black.withAlphaComponent(0.75).setFill()
        path.fill()
        let inner = track.insetBy(dx: 1.5, dy: 1.5)
        let bar = NSBezierPath(roundedRect: inner, xRadius: inner.height / 2, yRadius: inner.height / 2)
        bar.addClip()
        NSColor.white.setFill()
        NSRect(x: inner.minX, y: inner.minY, width: inner.width * fraction, height: inner.height).fill()
    }
}

/// Antrean unduhan: batas konkurensi, persistensi, polling status aria2.
/// Status UI (`items`, `history`, `@Published`) diisolasi ke main actor.
@MainActor
final class QueueManager: ObservableObject {
    static let shared = QueueManager()

    @Published private(set) var items: [DownloadItem] = []
    /// Arsip unduhan selesai — tidak ikut diproses antrean.
    @Published private(set) var history: [DownloadItem] = []
    @Published var speedHistory: [Double] = []
    /// Slow mode: batasi semua unduhan ke 1 KB/s (pause semu).
    @Published var slowMode: Bool = false {
        didSet {
            settings.slowMode = slowMode
            // Batas global diterapkan sekali oleh `settings.didSet` →
            // `applyBandwidthLimit`. Di sini hanya restart media.
            applySlowMode()
        }
    }
    @Published var settings: AppSettings = .default {
        didSet {
            // Skala UI dibaca oleh `gettoFont` (helper bebas) dari UserDefaults.
            // Menulis di sini membuat perubahan langsung berlaku di semua view
            // yang meng-observe `settings` tanpa perlu restart aplikasi.
            UserDefaults.standard.set(settings.uiScale, forKey: "getto.uiScale")
            // Debounce agresif: Settings bisa mengubah field per keystroke.
            scheduleSettingsSave()
            if aria2.isRunning { applyBandwidthLimitDebounced() }
            // Tepi toggle aksi daya (mati/tidur): nyalakan → evaluasi langsung
            // (mis. semua sudah selesai); matikan → batalkan jadwal tertunda.
            let wasArmed = oldValue.shutdownWhenDone || oldValue.sleepWhenDone
            let isArmed = settings.shutdownWhenDone || settings.sleepWhenDone
            if !wasArmed && isArmed { maybeScheduleShutdown() }
            if wasArmed && !isArmed { cancelPendingShutdown() }
        }
    }

    enum EngineHealth: String { case unknown, starting, running, failed }

    @Published var engineHealth: EngineHealth = .unknown
    @Published var engineError: String?
    private var engineRetryTask: Task<Void, Never>?
    private var engineRetryAttempts = 0
    private var isStopping = false

    /// Koalesensi tulis settings (tiap perubahan field) dan RPC batas bandwidth.
    private var settingsSaveWorkItem: DispatchWorkItem?
    private var bandwidthApplyWorkItem: DispatchWorkItem?
    private var lastAppliedGlobalLimitKBps: Int?
    private var lastAppliedMaxConcurrent: Int?

    let aria2 = Aria2Engine()
    private var pollTimer: Timer?
    private var lastProgressSave = Date.distantPast
    private var saveWorkItem: DispatchWorkItem?
    private var pathMonitor: NWPathMonitor?
    private var wasOffline = false
    /// Jaringan mahal (hotspot/tethering) → hemat daya.
    private var networkIsExpensive = false
    /// Status daya untuk mode hemat otomatis.
    private var onBatteryPower = false
    private var lowPowerMode = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var powerObserver: NSObjectProtocol?
    /// Item yang benar-benar memakai slot mesin. Torrent yang sedang seeding
    /// juga memakai slot, jadi harus ikut dihitung (dulu tidak, sehingga
    /// batas unduhan bersamaan bisa terlampaui).
    private var runningCount: Int {
        items.filter { $0.status == .downloading || $0.status == .seeding }.count
    }

    private let store: any PersistenceStoring

    private init(store: any PersistenceStoring = PersistenceStore.shared) {
        self.store = store
        settings = store.loadSettings()
        UserDefaults.standard.set(settings.uiScale, forKey: "getto.uiScale")
        slowMode = settings.slowMode
        items = self.store.loadQueue()
        history = self.store.loadHistory()
        // Sinkronisasi sekali saat launch (toggle UI memakai LoginItemManager).
        if LoginItemManager.isEnabled != settings.launchAtLogin {
            LoginItemManager.setEnabled(settings.launchAtLogin)
        }
        // aria2 gid tidak bertahan antar sesi → reset engineId item yang belum selesai.
        // `.seeding` juga harus di-antre ulang: kalau dibiarkan dengan gid nil,
        // tidak ada yang polling dan item macet selamanya.
        for i in items.indices where items[i].status != .completed {
            items[i].engineId = nil
            if items[i].status == .downloading || items[i].status == .seeding {
                items[i].status = .queued
            }
        }
        aria2.onDaemonTermination = { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isStopping else { return }
                if self.engineHealth != .failed {
                    self.engineHealth = .failed
                    self.engineError = NSLocalizedString("engine.unavailable",
                        value: "Mesin unduh tidak dapat dijalankan. Periksa instalasi Getto lalu coba lagi.",
                        comment: "")
                }
                // Gid lama sudah tidak berlaku: jangan biarkan polling memakainya.
                for i in self.items.indices
                where !self.items[i].isMedia &&
                      (self.items[i].status == .downloading || self.items[i].status == .seeding) {
                    self.items[i].engineId = nil
                    self.items[i].status = .queued
                }
                self.scheduleEngineRetry()
            }
        }
    }

    // MARK: - Lifecycle

    func start() async {
        // Idempoten: `.onAppear` bisa terpanggil ulang saat jendela dibuka lagi.
        // Jangan reset hitungan retry / mulai timer ganda saat sudah berjalan.
        if engineHealth == .running || engineHealth == .starting { return }
        // Server lokal untuk ekstensi: jalan terlepas dari status aria2.
        isStopping = false
        LocalHTTPServer.shared.start()
        engineHealth = .starting
        engineError = nil
        do {
            try await aria2.ensureRunning(settings: settings)
            guard aria2.isRunning else {
                throw EngineError.launchFailed("Mesin aria2 berhenti saat startup.")
            }
            lastAppliedGlobalLimitKBps = nil
            lastAppliedMaxConcurrent = nil
            engineHealth = .running
            engineRetryAttempts = 0
            engineRetryTask?.cancel()
            engineRetryTask = nil
            if slowMode { try? await aria2.setGlobalSpeedLimit(kbps: 1) }
            // Terapkan batas konkurensi efektif (hemat daya bisa < setting).
            applyBandwidthLimit()
            // Lanjutkan otomatis item yang masih queued (maks konkurensi)
            mainRun { self.launchNextIfNeeded() }
            startPolling()
            startBandwidthScheduler()
            startReachability()
            startSystemObservers()
            refreshPowerState()
        } catch {
            Logger.log("aria2 start gagal: \(error)")
            engineHealth = .failed
            engineError = NSLocalizedString("engine.unavailable", value: "Mesin unduh tidak dapat dijalankan. Periksa instalasi Getto lalu coba lagi.", comment: "")
            NotificationService.shared.notifyFailed(fileName: "Getto", reason: engineError ?? "")
            // Polling tetap harus jalan: item HTTP yang memakai URLSession
            // tidak bergantung pada aria2 dan tetap perlu dipantau.
            if pollTimer == nil { startPolling() }
            scheduleEngineRetry()
        }
    }

    /// Backoff eksponensial saat mesin gagal start (1, 2, 4, 8 detik…).
    private func scheduleEngineRetry() {
        engineRetryTask?.cancel()
        guard engineRetryAttempts < settings.maxEngineRetryAttempts else { return }
        let attempt = engineRetryAttempts
        engineRetryAttempts += 1
        engineRetryTask = Task { @MainActor in
            let delay = UInt64(pow(2.0, Double(attempt))) * 1_000_000_000
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            await self.start()
        }
    }

    /// Tombol "Coba lagi" di banner error.
    func retryEngineNow() {
        engineRetryTask?.cancel()
        engineRetryTask = nil
        engineRetryAttempts = 0
        Task { await start() }
    }

    // MARK: - Bandwidth scheduler

    /// Murni: apakah jam `now` berada dalam jendela [start, end).
    /// Rentang lintas tengah malam didukung (mis. 23 → 7).
    nonisolated static func isWithinBandwidthWindow(now: Date = Date(), start: Int, end: Int) -> Bool {
        let hour = Calendar.current.component(.hour, from: now)
        let s = ((start % 24) + 24) % 24
        let e = ((end % 24) + 24) % 24
        if s == e { return true }
        if s < e { return hour >= s && hour < e }
        return hour >= s || hour < e
    }

    private var bandwidthTimer: Timer?

    private func startBandwidthScheduler() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.bandwidthTimer?.invalidate()
            self.bandwidthTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
                Task { @MainActor in self.applyBandwidthLimit() }
            }
            self.applyBandwidthLimit()
        }
    }

    /// Satu jalur tunggal untuk RPC batas global. Debounce + cache nilai
    /// terakhir mencegah duplikat RPC (toggle slow mode dulu mengirim dua kali).
    private func applyBandwidthLimitDebounced() {
        bandwidthApplyWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Task { @MainActor in self.applyBandwidthLimit() }
        }
        bandwidthApplyWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Terapkan batas sesuai jendela waktu. Mode lambat selalu menang (1 KB/s).
    private func applyBandwidthLimit() {
        guard aria2.isRunning else { return }
        let kbps: Int
        if slowMode {
            kbps = 1
        } else if settings.bandwidthScheduleEnabled,
                  Self.isWithinBandwidthWindow(start: settings.bandwidthStartHour,
                                               end: settings.bandwidthEndHour) {
            kbps = settings.scheduledSpeedLimitKBps
        } else {
            kbps = settings.globalSpeedLimitKBps
        }
        if lastAppliedGlobalLimitKBps != kbps {
            lastAppliedGlobalLimitKBps = kbps
            Task {
                do {
                    try await self.aria2.setGlobalSpeedLimit(kbps: kbps)
                } catch {
                    // Gagal → jangan anggap sudah terpasang; percobaan berikutnya
                    // (timer / perubahan settings) akan mengulang rpc.
                    self.lastAppliedGlobalLimitKBps = nil
                }
            }
        }
        // aria2 juga membatasi unduhan bersamaan sendiri; saat hemat daya
        // aktif nilainya harus ikut turun (didukung changeGlobalOption).
        let maxConcurrent = effectiveMaxConcurrentDownloads
        if lastAppliedMaxConcurrent != maxConcurrent {
            lastAppliedMaxConcurrent = maxConcurrent
            Task {
                do {
                    try await self.aria2.setMaxConcurrentDownloads(maxConcurrent)
                } catch {
                    self.lastAppliedMaxConcurrent = nil
                }
            }
        }
    }

    func toggleSlowMode() {
        slowMode.toggle()
    }

    /// Terapkan batas ke aria2 yang sedang berjalan (media baru ikut via limit-rate).
    /// Media yang sedang berjalan di-restart agar limit baru berlaku realtime
    /// (yt-dlp resume .part, hanya jeda ~1-2 detik).
    private func applySlowMode() {
        Logger.log("slowMode=\(slowMode)")
        // Tidak memanggil `setGlobalSpeedLimit` di sini: `settings.slowMode`
        // sudah berubah dan `settings.didSet` akan menjalankannya sekali.
        for item in items where item.isMedia && item.status == .downloading {
            restartMediaForSlowMode(item)
        }
    }

    /// Hentikan proses media lama lalu luncurkan ulang dengan limit saat ini.
    /// Status tetap downloading; guard generasi di catch mengabaikan error task lama.
    private func restartMediaForSlowMode(_ item: DownloadItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              items[idx].status == .downloading else { return }
        Logger.log("slowMode restart \(items[idx].fileName)")
        mediaTasks[item.id]?.cancel()
        if let proc = mediaProcesses[item.id] {
            proc.terminate()
            mediaProcesses.removeValue(forKey: item.id)
        }
        launch(items[idx])
    }

    func stop() {
        isStopping = true
        pollTimer?.invalidate()
        pollTimer = nil
        bandwidthTimer?.invalidate()
        bandwidthTimer = nil
        // Batalkan SEMUA task tertunda: retry engine bisa menyalakan ulang aria2
        // setelah shutdown, retry item bisa meluncurkan unduhan baru.
        engineRetryTask?.cancel()
        engineRetryTask = nil
        shutdownTask?.cancel()
        shutdownTask = nil
        saveWorkItem?.cancel()
        saveWorkItem = nil
        settingsSaveWorkItem?.cancel()
        settingsSaveWorkItem = nil
        bandwidthApplyWorkItem?.cancel()
        bandwidthApplyWorkItem = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        stopSystemObservers()
        for task in retryTasks.values { task.cancel() }
        retryTasks.removeAll()
        for task in probeTasks.values { task.cancel() }
        probeTasks.removeAll()
        for task in torrentPrepareTasks.values { task.cancel() }
        torrentPrepareTasks.removeAll()
        for task in mediaTasks.values { task.cancel() }
        mediaTasks.removeAll()
        URLSessionEngine.shared.cancelAll()
        aria2.shutdown()
        LocalHTTPServer.shared.stop()
        EngineProcessManager.shared.terminateAll()
        saveNow()
        // Jangan sampai perubahan settings terakhir hilang karena debounce.
        store.saveSettings(settings)
        store.flush()
    }

    /// Jaringan kembali setelah putus: coba lancarkan antrean yang tertahan.
    private func startReachability() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let online = path.status == .satisfied
            let expensive = path.isExpensive
            Task { @MainActor in
                let wasOffline = self.wasOffline
                self.wasOffline = !online
                self.networkIsExpensive = expensive
                guard online, wasOffline else {
                    // Hotspot ↔ Wi-Fi mengubah batas konkurensi hemat daya.
                    self.launchNextIfNeeded()
                    return
                }
                Logger.log("jaringan kembali — lanjutkan antrean")
                self.launchNextIfNeeded()
            }
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
        pathMonitor = monitor
    }

    // MARK: - Tidur/bangun & hemat daya

    /// Daftarkan observer bangun-dari-tidur dan perubahan mode daya.
    /// Idempoten: dipanggil ulang saat `start()` dipanggil lagi.
    private func startSystemObservers() {
        guard workspaceObservers.isEmpty, powerObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.handleSystemWake() }
        })
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { _ in
            Logger.log("sistem akan tidur")
        })
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.refreshPowerState() }
        }
    }

    private func stopSystemObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { center.removeObserver(observer) }
        workspaceObservers.removeAll()
        if let powerObserver { NotificationCenter.default.removeObserver(powerObserver) }
        powerObserver = nil
    }

    /// Setelah bangun: aria2 bisa mati atau socket basi. Nyalakan ulang bila
    /// perlu, terapkan ulang batas bandwidth, lalu lancarkan antrean.
    func handleSystemWake() {
        Logger.log("bangun dari tidur")
        refreshPowerState()
        guard !isStopping else { return }
        if aria2.isRunning {
            lastAppliedGlobalLimitKBps = nil
            applyBandwidthLimit()
            launchNextIfNeeded()
        } else {
            engineHealth = .unknown
            Task { await start() }
        }
    }

    private func refreshPowerState() {
        lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        onBatteryPower = Self.isOnBatteryPower()
        // Hemat daya mengubah batas konkurensi efektif → sinkronkan ke aria2.
        if aria2.isRunning { applyBandwidthLimit() }
        launchNextIfNeeded()
    }

    /// True bila Mac berjalan dari baterai. IOKit.ps tidak butuh izin apa pun.
    nonisolated static func isOnBatteryPower() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else { continue }
            if (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSBatteryPowerValue { return true }
        }
        return false
    }

    /// Hemat daya aktif saat baterai, Low Power Mode, atau hotspot/tethering.
    var powerSaverActive: Bool {
        settings.powerSaverEnabled && (lowPowerMode || onBatteryPower || networkIsExpensive)
    }

    /// Batas unduhan bersamaan efektif (mode hemat membatasi ke 1).
    var effectiveMaxConcurrentDownloads: Int {
        let base = max(1, settings.maxConcurrentDownloads)
        return powerSaverActive ? min(base, 1) : base
    }

    // MARK: - Tambah unduhan

    /// Header yang BOLEH diterima dari sumber tidak tepercaya (URL scheme /
    /// ekstensi). Mencegah request/header injection: `Authorization`, `Host`,
    /// `Content-Length`, dan karakter CR/LF ditolak. Auth dari Pengaturan
    /// ditambahkan terpisah di `effectiveHeaders(for:)`.
    nonisolated static func sanitizedHeaders(_ input: [String: String]) -> [String: String] {
        let exact: Set<String> = [
            "user-agent", "accept", "accept-language", "accept-encoding",
            "referer", "cookie", "origin", "range", "content-type"
        ]
        let prefixes = ["sec-ch-ua", "x-"]
        // Kunci disimpan lowercase secara kanonik, sama seperti nilai header
        // milik Pengaturan. Tanpa ini "Cookie" dan "cookie" menjadi dua entri.
        var out = HTTPHeaderSet()
        for (rawKey, rawValue) in input {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let validKey = !key.isEmpty && key.utf8.allSatisfy { byte in
                byte >= 0x21 && byte <= 0x7e && byte != 0x3a // token RFC, tanpa ':'
            }
            guard validKey, exact.contains(key) || prefixes.contains(where: { key.hasPrefix($0) }) else {
                Logger.log("header ditolak: \(key)")
                continue
            }
            // Samakan dengan `sanitizedHeaderValue`: buang SEMUA karakter
            // kontrol (< 0x20) dan DEL (0x7F), bukan hanya CR/LF/NUL.
            let value = String(String.UnicodeScalarView(rawValue.unicodeScalars.filter {
                $0.value >= 0x20 && $0.value != 0x7F
            }))
            guard !value.isEmpty else { continue }
            out.set(key, value)
        }
        return out.dictionary
    }

    /// Bangun header HTTP dari parameter scheme getto://add
    /// (cookies, referer, dan profil browser asli dari ekstensi).
    nonisolated static func headersFromScheme(_ comps: URLComponents) -> [String: String] {
        var headers: [String: String] = [:]
        let items = comps.queryItems ?? []
        if let c = items.first(where: { $0.name == "cookies" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            headers["Cookie"] = c
        }
        if let r = items.first(where: { $0.name == "referer" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
            headers["Referer"] = r
        }
        // Profil browser (UA + client hint) — wajib agar cookie sesi situs
        // tetap sah; tanpa ini situs menolak dengan "access denied".
        if let encoded = items.first(where: { $0.name == "h" })?.value,
           let data = Data(base64Encoded: encoded),
           let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] {
            for (k, v) in dict where !k.isEmpty && !v.isEmpty { headers[k] = v }
        }
        return sanitizedHeaders(headers)
    }

    // MARK: - Helper validasi & sanitasi (murni, aman dipanggil dari mana saja)

    /// ID ekstensi Chrome adalah 32 karakter `[a-p]` huruf kecil. Memvalidasi
    /// mencegah ID sembarangan ditulis ke `allowed_origins`/`allowed_extensions`
    /// dan mendapatkan token server lokal.
    nonisolated static func isValidExtensionID(_ id: String) -> Bool {
        guard id.utf8.count == 32 else { return false }
        return id.utf8.allSatisfy { $0 >= 0x61 && $0 <= 0x70 } // a...p
    }

    /// Riwayat adalah arsip jangka panjang: jangan pernah menyimpan cookie atau
    /// header otorisasi di `history.json`, walau file-nya berizin 0600.
    nonisolated static func sanitizeHistoryItem(_ item: DownloadItem) -> DownloadItem {
        var copy = item
        copy.headers = [:]
        return copy
    }

    /// Status yang menandakan Getto benar-benar memegang unduhan hasil takeover.
    /// Ekstensi hanya boleh membatalkan unduhan Chrome setelah mencapai salah
    /// satu dari status ini (bukan sekadar "accepted/queued").
    nonisolated static func isTerminalTakeoverStatus(_ status: String) -> Bool {
        switch status.lowercased() {
        case "downloading", "seeding", "completed": return true
        default: return false
        }
    }

    /// Terapkan metadata yang dikirim ekstensi saat takeover (nama file asli,
    /// ukuran, dan prioritas) ke item yang baru dibuat.
    func applyIncomingMetadata(id: UUID, filename: String?, fileSize: Int64?, priority: Int?) {
        applyIncomingMetadataToItem(id: id, filename: filename, fileSize: fileSize, priority: priority)
        save()
    }

    /// Versi tanpa save: dipakai `addLinks` agar metadata diterapkan SEBELUM
    /// antrean diluncurkan dan hanya untuk item baru.
    private func applyIncomingMetadataToItem(id: UUID, filename: String?,
                                             fileSize: Int64?, priority: Int?) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        if let filename, !filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var safe = DownloadItem.sanitizedFileName(filename)
            if (safe as NSString).pathExtension.isEmpty {
                let ext = (items[idx].fileName as NSString).pathExtension
                if !ext.isEmpty { safe += "." + ext }
            }
            items[idx].fileName = safe
            // Pakai folder item itu sendiri, bukan folder global saat ini:
            // pengguna bisa mengganti folder unduhan antara /add dan callback.
            let currentDir = (items[idx].destinationPath as NSString).deletingLastPathComponent
            let dir = currentDir.isEmpty ? settings.downloadDirectory : currentDir
            items[idx].destinationPath = (dir as NSString).appendingPathComponent(safe)
        }
        if let fileSize, fileSize > 0 { items[idx].totalBytes = fileSize }
        if let priority { items[idx].priority = min(2, max(0, priority)) }
    }

    /// Pecah input multi-baris menjadi item; kembalikan item yang dibuat.
    @discardableResult
    func addLinks(_ rawText: String, headers: [String: String] = [:],
                  incomingFilename: String? = nil, incomingFileSize: Int64? = nil,
                  incomingPriority: Int? = nil) -> [DownloadItem] {
        cancelPendingShutdown()
        // Terima banyak URL per baris ATAU dipisah spasi.
        let urls = ClipboardService.extractURLs(from: rawText)
        let cleanHeaders = QueueManager.sanitizedHeaders(headers)
        var created: [DownloadItem] = []
        // Hanya item yang benar-benar BARU boleh menerima metadata takeover.
        // URL duplikat mengembalikan item lama yang mungkin sedang berjalan.
        var newIDs: [UUID] = []
        for url in urls {
            // Normalisasi Google Drive → link download langsung (hindari
            // halaman konfirmasi virus-scan untuk file besar).
            let normalized = googleDriveDirectURL(url) ?? url
            // Jangan duplikat URL yang masih aktif (queued/downloading) — cukup kembalikan item lama.
            // Status yang masih "memegang" URL ini: jangan buat item duplikat.
            // `paused`/`seeding` dulu terlewat sehingga URL yang dijeda bisa
            // ditambahkan dua kali dan menulis berkas yang sama.
            let liveStatuses: Set<DownloadStatus> = [.queued, .downloading, .paused, .seeding]
            if let existing = items.first(where: { $0.urlString == normalized && liveStatuses.contains($0.status) }) {
                created.append(existing)
                continue
            }
            // "skip": lewati sejak awal, jangan buat item yang menunjuk ke
            // berkas lama (dulu item tetap dibuat dengan nama identik).
            if settings.duplicateBehavior == "skip" {
                let name = DownloadItem.sanitizedFileName(DownloadItem.fileNameFrom(urlString: normalized))
                // Folder aturan-domain harus ikut diperiksa: dulu hanya folder
                // global, sehingga file yang sudah ada di subfolder domain
                // tetap dibuatkan item duplikat.
                var dir = settings.downloadDirectory
                if let folder = Self.domainFolder(for: normalized, rules: settings.domainFolderRules) {
                    dir = (dir as NSString).appendingPathComponent(folder)
                }
                let candidates = ClipboardService.isVideoURL(normalized)
                    ? [name, name + ".mp4"] : [name]
                if candidates.contains(where: {
                    FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent($0))
                }) { continue }
            }
            let item: DownloadItem
            if normalized.lowercased().hasPrefix("magnet:?") {
                item = addMagnet(normalized)
            } else if ClipboardService.isVideoURL(normalized) || isStreamingManifestURL(normalized) {
                item = addMediaPlaceholder(url: normalized, headers: cleanHeaders)
            } else {
                item = addHTTP(url: normalized, headers: cleanHeaders)
            }
            created.append(item)
            newIDs.append(item.id)
        }
        if incomingFilename != nil || incomingFileSize != nil || incomingPriority != nil {
            for id in newIDs {
                applyIncomingMetadataToItem(id: id, filename: incomingFilename,
                                            fileSize: incomingFileSize, priority: incomingPriority)
            }
        }
        save()
        // Torrent butuh pemilihan file dulu (file .torrent/magnet dari link).
        for item in created where item.kind == .torrent && item.status == .paused {
            prepareTorrentSelection(item)
        }
        launchNextIfNeeded()
        return created
    }

    /// Render template nama file. Placeholder: {filename}, {title}, {site},
    /// {date}, {quality}, {id}. Kembalikan nil bila template kosong.
    nonisolated static func renderedFileName(template: String, base: String, urlString: String,
                                 title: String? = nil, videoID: String? = nil,
                                 quality: String? = nil) -> String? {
        let t = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let probe = DownloadItem(urlString: urlString, fileName: base, destinationPath: "")
        let host = probe.websiteHost
        var out = t
        out = out.replacingOccurrences(of: "{filename}", with: base)
        out = out.replacingOccurrences(of: "{title}", with: title ?? base)
        out = out.replacingOccurrences(of: "{site}", with: host == "—" ? "download" : host)
        out = out.replacingOccurrences(of: "{date}", with: fmt.string(from: Date()))
        out = out.replacingOccurrences(of: "{quality}", with: quality ?? "")
        out = out.replacingOccurrences(of: "{id}", with: videoID ?? "")
        return DownloadItem.sanitizedFileName(out)
    }

    /// Subfolder aturan-domain untuk URL ini (cocok persis, lalu domain induk).
    /// Murni, bisa diuji.
    nonisolated static func domainFolder(for urlString: String, rules: [String: String]) -> String? {
        guard let rawHost = URL(string: urlString)?.host?.lowercased(), !rawHost.isEmpty else { return nil }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        func clean(_ raw: String) -> String? {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            let s = DownloadItem.sanitizedFileName(t)
            return s == "unduhan" ? nil : s
        }
        var normalized: [String: String] = [:]
        for (key, value) in rules {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !k.isEmpty else { continue }
            normalized[k.hasPrefix("www.") ? String(k.dropFirst(4)) : k] = value
        }
        if let exact = normalized[host] { return clean(exact) }
        let parent = normalized.keys
            .filter { host.hasSuffix("." + $0) }
            .max(by: { $0.count < $1.count })
        return parent.flatMap { clean(normalized[$0] ?? "") }
    }

    private func resolvedDestination(fileName: String, urlString: String? = nil) -> (dir: String, finalName: String) {
        var dir = settings.downloadDirectory
        if let urlString, let folder = Self.domainFolder(for: urlString, rules: settings.domainFolderRules) {
            dir = (dir as NSString).appendingPathComponent(folder)
        }
        var name = DownloadItem.sanitizedFileName(fileName)
        let fm = FileManager.default
        switch settings.duplicateBehavior {
        case "skip":
            if fm.fileExists(atPath: (dir as NSString).appendingPathComponent(name)) { return (dir, name) }
        case "overwrite":
            break
        default: // rename
            var candidate = name
            var n = 1
            while fm.fileExists(atPath: (dir as NSString).appendingPathComponent(candidate)) {
                let base = (name as NSString).deletingPathExtension
                let ext = (name as NSString).pathExtension
                candidate = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
                n += 1
            }
            name = candidate
        }
        return (dir, name)
    }

    func addHTTP(url: String, headers: [String: String] = [:]) -> DownloadItem {
        var name = DownloadItem.fileNameFrom(urlString: url)
        let (dir, final) = resolvedDestination(fileName: name, urlString: url)
        name = final
        var item = DownloadItem(urlString: url, fileName: name, destinationPath: (dir as NSString).appendingPathComponent(name), kind: .http)
        item.headers = headers
        items.insert(item, at: 0)
        // Probe metadata sekali (single flight): update UI cepat + dipakai
        // ulang saat launch agar nama `out` aria2 selalu benar.
        let itemId = item.id
        let itemHeaders = headers
        probeTasks[itemId] = Task { () -> ProbeInfo in
            await QueueManager.probeLimiter.acquire()
            let info = await self.probeHEADInfo(urlString: url, headers: itemHeaders)
            await QueueManager.probeLimiter.release()
            mainRun {
                // Update UI saja (rename hanya selagi queued/belum jalan).
                if let idx = self.items.firstIndex(where: { $0.id == itemId }),
                   self.items[idx].status == .queued {
                    self.applyProbeInfo(info, to: itemId, allowRename: true)
                }
            }
            return info
        }
        return item
    }

    func addMediaPlaceholder(url: String, headers: [String: String] = [:]) -> DownloadItem {
        var base = DownloadItem.fileNameFrom(urlString: url)
        // Manifest HLS/DASH bukan nama file media sebenarnya: buang ekstensinya
        // agar hasilnya tidak dinamai "index.m3u8.mp4".
        if ["m3u8", "mpd"].contains((base as NSString).pathExtension.lowercased()) {
            base = (base as NSString).deletingPathExtension
        }
        let name = DownloadItem.sanitizedFileName(base)
        let (dir, final) = resolvedDestination(fileName: name + ".mp4", urlString: url)
        var item = DownloadItem(urlString: url, fileName: final, destinationPath: (dir as NSString).appendingPathComponent(final), kind: .video)
        item.headers = headers
        items.insert(item, at: 0)
        return item
    }

    /// Ganti nama placeholder media dengan judul asli dari pratinjau yt-dlp.
    func applyMediaTitle(id: UUID, title: String, ext: String,
                         videoID: String? = nil, quality: String? = nil) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        var name = Self.renderedFileName(
            template: settings.filenameTemplate, base: title,
            urlString: items[idx].urlString, title: title,
            videoID: videoID, quality: quality) ?? DownloadItem.sanitizedFileName(title)
        if (name as NSString).pathExtension.lowercased() != ext.lowercased() {
            name += "." + ext.lowercased()
        }
        let dir = (items[idx].destinationPath as NSString).deletingLastPathComponent
        var candidate = name
        var n = 1
        let fm = FileManager.default
        while fm.fileExists(atPath: (dir as NSString).appendingPathComponent(candidate)) {
            let base = (name as NSString).deletingPathExtension
            candidate = "\(base) (\(n)).\(ext.lowercased())"
            n += 1
        }
        items[idx].fileName = candidate
        items[idx].destinationPath = (dir as NSString).appendingPathComponent(candidate)
        save()
    }

    /// Tambah file Metalink (`.metalink`/`.meta4`): satu item per entri
    /// `<file>`, dengan URL cadangan sebagai mirror yang dicoba aria2.
    @discardableResult
    func addMetalinkFile(_ fileURL: URL) -> [DownloadItem] {
        cancelPendingShutdown()
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let entries = MetalinkParser.parse(data)
        guard !entries.isEmpty else {
            Logger.log("Metalink kosong/tidak valid: \(fileURL.lastPathComponent)")
            return []
        }
        var created: [DownloadItem] = []
        for entry in entries {
            guard let primary = entry.urls.first else { continue }
            let rawName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? DownloadItem.fileNameFrom(urlString: primary) : entry.name
            let (dir, final) = resolvedDestination(fileName: DownloadItem.sanitizedFileName(rawName),
                                                  urlString: primary)
            var item = DownloadItem(urlString: primary, fileName: final,
                                    destinationPath: (dir as NSString).appendingPathComponent(final), kind: .http)
            item.mirrorURLs = Array(entry.urls.dropFirst())
            if let size = entry.size, size > 0 { item.totalBytes = size }
            items.insert(item, at: 0)
            created.append(item)
        }
        save()
        launchNextIfNeeded()
        return created
    }

    func addMagnet(_ uri: String) -> DownloadItem {
        let name = DownloadItem.sanitizedFileName("magnet-\(String(uri.suffix(12)))")
        let (dir, final) = resolvedDestination(fileName: name)
        var item = DownloadItem(urlString: uri, fileName: final, destinationPath: (dir as NSString).appendingPathComponent(final), kind: .torrent)
        item.status = .paused
        items.insert(item, at: 0)
        return item
    }

    /// State sheet pemilih file torrent. `id` = id item yang sedang disiapkan.
    struct TorrentSelectionState: Identifiable {
        let id: UUID
        let gid: String
        let files: [TorrentFileEntry]
        let itemName: String
    }

    @Published var torrentSelection: TorrentSelectionState?
    private var torrentPrepareTasks: [UUID: Task<Void, Never>] = [:]

    func addTorrentFile(_ fileURL: URL, selectedIndexes: [Int]? = nil) {
        cancelPendingShutdown()
        let name = fileURL.deletingPathExtension().lastPathComponent
        let (dir, final) = resolvedDestination(fileName: name)
        var item = DownloadItem(urlString: fileURL.absoluteString, fileName: final,
                                destinationPath: (dir as NSString).appendingPathComponent(final), kind: .torrent)
        // Jeda sampai pemilihan file selesai — jangan langsung masuk antrean.
        item.status = .paused
        items.insert(item, at: 0)
        if let idx = selectedIndexes {
            item.selectedTorrentFileIndexes = idx
            if let i = items.firstIndex(where: { $0.id == item.id }) { items[i] = item }
        }
        save()
        prepareTorrentSelection(item)
    }

    /// Tambah torrent ke aria2 dalam keadaan jeda, ambil daftar file, lalu
    /// minta pengguna memilih. Magnet menunggu metadata (maks 15 dtk).
    func prepareTorrentSelection(_ item: DownloadItem) {
        let itemID = item.id
        torrentPrepareTasks[itemID]?.cancel()
        torrentPrepareTasks[itemID] = Task { @MainActor in
            defer { self.torrentPrepareTasks.removeValue(forKey: itemID) }
            do {
                try await self.aria2.ensureRunning(settings: self.settings)
                let dir = (item.destinationPath as NSString).deletingLastPathComponent
                let limit = self.settings.torrentDownloadLimitKBps
                let isMagnet = item.urlString.lowercased().hasPrefix("magnet:")
                let gid: String
                if isMagnet {
                    gid = try await self.aria2.addTorrent(
                        source: .magnet(item.urlString), destinationDirectory: dir,
                        downloadLimitKBps: limit)
                } else if let fileURL = URL(string: item.urlString), fileURL.isFileURL {
                    gid = try await self.aria2.addTorrent(
                        source: .torrentFile(fileURL), destinationDirectory: dir,
                        paused: true, downloadLimitKBps: limit)
                } else if let remote = URL(string: item.urlString),
                          ["http", "https", "ftp"].contains(remote.scheme?.lowercased() ?? "") {
                    var request = URLRequest(url: remote)
                    request.timeoutInterval = 20
                    // Sama seperti jalur unduhan torrent: cookie/auth/UA harus
                    // ikut agar .torrent di situs berproteksi bisa diambil.
                    for (k, v) in self.effectiveHeaders(for: item) {
                        request.setValue(v, forHTTPHeaderField: k)
                    }
                    let (tmp, expectedLength) = try await Self.downloadTemporary(request)
                    // Metadata .torrent itu kecil; tolak halaman HTML/hasil aneh.
                    let maxTorrentBytes: Int64 = 20 * 1024 * 1024
                    let size = ((try? FileManager.default.attributesOfItem(atPath: tmp.path))?[.size] as? NSNumber)?.int64Value ?? 0
                    guard size > 0, size <= maxTorrentBytes,
                          expectedLength <= maxTorrentBytes else {
                        try? FileManager.default.removeItem(at: tmp)
                        throw EngineError.userFriendly(
                            NSLocalizedString("err.torrentFile", value: "File torrent tidak valid atau terlalu besar.", comment: ""))
                    }
                    let newGid = try await self.aria2.addTorrent(
                        source: .torrentFile(tmp), destinationDirectory: dir,
                        paused: true, downloadLimitKBps: limit)
                    try? FileManager.default.removeItem(at: tmp)
                    gid = newGid
                } else {
                    throw EngineError.invalidURL
                }
                guard !Task.isCancelled else {
                    try? await self.aria2.cancel(engineId: gid)
                    return
                }
                var files: [TorrentFileEntry] = []
                if isMagnet {
                    for _ in 0..<30 {
                        files = (try? await self.aria2.torrentFiles(engineId: gid)) ?? []
                        if !files.isEmpty { break }
                        try await Task.sleep(nanoseconds: 500_000_000)
                    }
                    if !files.isEmpty { try? await self.aria2.pause(engineId: gid) }
                } else {
                    files = try await self.aria2.torrentFiles(engineId: gid)
                }
                guard !Task.isCancelled else {
                    try? await self.aria2.cancel(engineId: gid)
                    return
                }
                if files.count <= 1 {
                    // Satu file (atau metadata belum terbaca): langsung jalan.
                    self.finishTorrentSelection(itemID: itemID, gid: gid,
                                                indexes: files.map(\.index))
                } else {
                    guard let i = self.items.firstIndex(where: { $0.id == itemID }) else { return }
                    self.items[i].engineId = gid
                    self.save()
                    self.torrentSelection = TorrentSelectionState(
                        id: itemID, gid: gid, files: files, itemName: self.items[i].fileName)
                }
            } catch {
                mainRun {
                    guard let i = self.items.firstIndex(where: { $0.id == itemID }) else { return }
                    self.items[i].status = .failed
                    self.items[i].errorMessage = friendlyErrorMessage(error.localizedDescription)
                    self.save()
                }
            }
        }
    }

    /// Terapkan pilihan file lalu lanjutkan unduhan torrent.
    func confirmTorrentSelection(indexes: [Int]) {
        guard let state = torrentSelection else { return }
        // Tangkap nilai dulu: selesai-kan apply (yang menjadwalkan Task RPC)
        // sebelum state sheet dibersihkan.
        let itemID = state.id
        let gid = state.gid
        let selected = indexes
        torrentPrepareTasks[itemID]?.cancel()
        finishTorrentSelection(itemID: itemID, gid: gid, indexes: selected)
        torrentSelection = nil
    }

    /// Batalkan pemilihan: buang item dan bersihkan gid dari aria2.
    func cancelTorrentSelection() {
        guard let state = torrentSelection else { return }
        torrentSelection = nil
        torrentPrepareTasks[state.id]?.cancel()
        if let i = items.firstIndex(where: { $0.id == state.id }) {
            items.remove(at: i)
            save()
        }
        let gid = state.gid
        Task { try? await self.aria2.cancel(engineId: gid) }
        launchNextIfNeeded()
    }

    private func finishTorrentSelection(itemID: UUID, gid: String, indexes: [Int]) {
        guard let i = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[i].engineId = gid
        if !indexes.isEmpty { items[i].selectedTorrentFileIndexes = indexes }
        // Jangan langsung `.downloading`: itu melewati `runningCount` dan bisa
        // membuat slot mesin melebihi maxConcurrentDownloads. Masukkan ke
        // antrean; `launchTorrent` akan melanjutkan gid yang sudah disiapkan.
        items[i].status = .queued
        items[i].errorMessage = nil
        save()
        launchNextIfNeeded()
    }

    /// Hasil probe metadata (nama server + ukuran). Satu flight per item.
    private struct ProbeInfo {
        var fileName: String?
        var totalBytes: Int64 = 0
        var etag: String?
        var lastModified: String?
        var acceptsRanges: Bool?
        var certificateWarning: String?
    }
    private var probeTasks: [UUID: Task<ProbeInfo, Never>] = [:]

    /// Menangkap kegagalan evaluasi sertifikat TLS saat probe metadata.
    /// URLSession tetap menolak koneksi (default handling), tapi alasannya
    /// bisa kita tampilkan ke pengguna, bukan hanya "error jaringan".
    private final class TrustWarningDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: String?
        var warning: String? { lock.lock(); defer { lock.unlock() }; return stored }

        func urlSession(_ session: URLSession,
                        didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            var error: CFError?
            if SecTrustEvaluateWithError(trust, &error) {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            let reason = error.map { CFErrorCopyDescription($0) as String }
                ?? NSLocalizedString("err.cert", value: "Sertifikat server tidak tepercaya.", comment: "")
            lock.lock(); stored = reason; lock.unlock()
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// Hasil probe yang Sendable (HTTPURLResponse sendiri bukan Sendable dan
    /// tidak boleh menyeberang dari konteks nonisolated ke MainActor).
    private struct ProbeResponse: Sendable {
        var statusCode: Int
        var headers: [String: String]
        var certificateWarning: String?

        func value(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }

    /// Jalankan satu request probe dengan delegate yang mencatat masalah
    /// sertifikat. Sengaja nonisolated: URLSession tidak perlu MainActor dan
    /// hasilnya sudah Sendable.
    nonisolated private func probeRequest(_ request: URLRequest) async -> ProbeResponse? {
        let delegate = TrustWarningDelegate()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let k = key as? String, let v = value as? String { headers[k] = v }
            }
            return ProbeResponse(statusCode: http.statusCode, headers: headers,
                                 certificateWarning: delegate.warning)
        } catch {
            return ProbeResponse(statusCode: 0, headers: [:],
                                 certificateWarning: delegate.warning)
        }
    }

    /// Batasi probe HEAD/GET metadata yang berjalan bersamaan. Menempel 200
    /// link dulu memicu 200 request serentak ke server yang sama.
    private actor ProbeLimiter {
        private let limit: Int
        private var active = 0
        private var waiters: [CheckedContinuation<Void, Never>] = []
        init(limit: Int) { self.limit = limit }
        func acquire() async {
            if active < limit { active += 1; return }
            await withCheckedContinuation { waiters.append($0) }
            active += 1
        }
        func release() {
            active = max(0, active - 1)
            if let next = waiters.first {
                waiters.removeFirst()
                next.resume()
            }
        }
    }
    private static let probeLimiter = ProbeLimiter(limit: 5)

    /// Parse Content-Disposition → nama file (dukung RFC 5987 filename*).
    /// Murni (bisa diuji).
    nonisolated static func filenameFromContentDisposition(_ cd: String) -> String? {
        // filename*=UTF-8''nama%20file.mp4
        if let star = cd.range(of: "filename*=") {
            var v = String(cd[star.upperBound...]).trimmingCharacters(in: .whitespaces)
            if let q = v.first, q == "\"" || q == "'" {
                v = String(v.dropFirst().prefix(while: { $0 != q }))
            } else {
                v = v.split(separator: ";").first.map(String.init) ?? v
            }
            if let utf = v.range(of: "UTF-8''", options: .caseInsensitive) {
                v = String(v[utf.upperBound...])
            }
            let clean = DownloadItem.sanitizedFileName(
                (v.removingPercentEncoding ?? v).trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")))
            if !clean.isEmpty { return clean }
        }
        if let r = cd.range(of: "filename=") {
            var v = String(cd[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let q = v.first, q == "\"" || q == "'" {
                v = String(v.dropFirst().prefix(while: { $0 != q }))
            } else {
                v = v.split(separator: ";").first.map(String.init) ?? v
            }
            let clean = DownloadItem.sanitizedFileName(
                (v.removingPercentEncoding ?? v).trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")))
            if !clean.isEmpty { return clean }
        }
        return nil
    }

    /// HEAD metadata (nama + ukuran). Bila HEAD tak memberi nama file
    /// (mis. Google Drive), coba GET 1 byte dan baca header responsnya.
    /// Gagal → info kosong (lanjut tanpa metadata).
    private func probeHEADInfo(urlString: String, headers: [String: String]) async -> ProbeInfo {
        guard let url = URL(string: urlString) else { return ProbeInfo() }
        var head = URLRequest(url: url)
        head.httpMethod = "HEAD"
        head.timeoutInterval = 10
        for (k, v) in headers { head.setValue(v, forHTTPHeaderField: k) }
        let headResult = await probeRequest(head)
        if let http = headResult, (200...299).contains(http.statusCode) {
            var info = probeInfoFromHeaders(http, fallbackURL: urlString)
            info.certificateWarning = http.certificateWarning
            if info.fileName != nil || info.totalBytes > 0 { return info }
        }
        // Fallback: GET 1 byte pertama — hanya header responsnya yang dibaca.
        // `data(for:)` dipakai (bukan `bytes(for:)`) karena AsyncBytes harus
        // diiterasi; kalau tidak, task tidak dikonsumsi dan koneksi menggantung.
        var get = URLRequest(url: url)
        get.httpMethod = "GET"
        get.timeoutInterval = 10
        get.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        for (k, v) in headers { get.setValue(v, forHTTPHeaderField: k) }
        let getResult = await probeRequest(get)
        guard let http = getResult, (200...299).contains(http.statusCode) else {
            return ProbeInfo(certificateWarning: getResult?.certificateWarning ?? headResult?.certificateWarning)
        }
        var info = probeInfoFromHeaders(http, fallbackURL: urlString)
        info.certificateWarning = getResult?.certificateWarning ?? headResult?.certificateWarning
        return info
    }

    private func probeInfoFromHeaders(_ http: ProbeResponse, fallbackURL: String) -> ProbeInfo {
        var total: Int64 = 0
        if let len = http.value("Content-Length"), let n = Int64(len), n > 0 {
            total = n
        } else if let cr = http.value("Content-Range"),
                  let slash = cr.split(separator: "/").last, let n = Int64(slash), n > 0 {
            total = n // "bytes 0-0/12345" → 12345
        }
        var name: String? = nil
        if let cd = http.value("Content-Disposition") {
            name = QueueManager.filenameFromContentDisposition(cd)
        }
        // Server yang menjawab 206 jelas mendukung range; selain itu baca
        // Accept-Ranges. Nilai nil = tidak diketahui (jangan memblokir resume).
        let acceptRanges = http.value("Accept-Ranges")?.lowercased()
        let accepts: Bool? = http.statusCode == 206 ? true
            : acceptRanges.map { $0.contains("bytes") }
        return ProbeInfo(fileName: name, totalBytes: total,
                         etag: http.value("ETag"),
                         lastModified: http.value("Last-Modified"),
                         acceptsRanges: accepts)
    }

    /// Terapkan hasil probe ke item (rename hanya sebelum diluncurkan agar
    /// tidak bentrok dengan `out` aria2 yang sudah jalan).
    private func applyProbeInfo(_ info: ProbeInfo, to id: UUID, allowRename: Bool) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        var changed = false
        if allowRename, let name = info.fileName, !name.isEmpty, items[idx].fileName != name {
            let templated = Self.renderedFileName(
                template: settings.filenameTemplate, base: name,
                urlString: items[idx].urlString) ?? name
            let (dir, final) = resolvedDestination(fileName: templated, urlString: items[idx].urlString)
            items[idx].fileName = final
            items[idx].destinationPath = (dir as NSString).appendingPathComponent(final)
            changed = true
        }
        if info.totalBytes > 0, items[idx].totalBytes != info.totalBytes {
            items[idx].totalBytes = info.totalBytes
            changed = true
        }
        // Jangan timpa validator lama saat ada data parsial: nilai lama justru
        // yang dipakai untuk memastikan resume tidak mencampur versi file.
        if !Self.hasPartialData(for: items[idx]) {
            if let etag = info.etag, items[idx].remoteETag != etag {
                items[idx].remoteETag = etag
                changed = true
            }
            if let modified = info.lastModified, items[idx].remoteLastModified != modified {
                items[idx].remoteLastModified = modified
                changed = true
            }
        }
        if let ranges = info.acceptsRanges, items[idx].acceptsRanges != ranges {
            items[idx].acceptsRanges = ranges
            changed = true
        }
        if let warning = info.certificateWarning, items[idx].securityWarning != warning {
            items[idx].securityWarning = warning
            changed = true
        }
        if let name = info.fileName, let warning = deceptiveFileNameWarning(name) {
            let text = warning == "bidi"
                ? NSLocalizedString("warn.bidi", value: "Nama file memakai karakter kontrol dua arah yang bisa menyamarkan ekstensi.", comment: "")
                : String(format: NSLocalizedString("warn.doubleExt", value: "Nama file punya ekstensi ganda yang mencurigakan (%@). Periksa sebelum membuka.", comment: ""), warning)
            if items[idx].securityWarning != text {
                items[idx].securityWarning = text
                changed = true
            }
        }
        if changed { save() }
    }

    /// Unduh file kecil (mis. `.torrent`) di konteks nonisolated. URLResponse
    /// tidak dikembalikan karena bukan Sendable.
    nonisolated private static func downloadTemporary(_ request: URLRequest) async throws -> (fileURL: URL, expectedLength: Int64) {
        let (url, response) = try await URLSession.shared.download(for: request)
        return (url, response.expectedContentLength)
    }

    /// Baca beberapa KB pertama respons di konteks nonisolated (untuk deteksi
    /// halaman tantangan). Mengembalikan status + cuplikan teks.
    nonisolated private static func fetchSnippet(_ request: URLRequest, limit: Int) async -> (statusCode: Int, snippet: String)? {
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            var data = Data()
            var count = 0
            for try await byte in bytes {
                data.append(byte)
                count += 1
                if count >= limit { break }
            }
            return (http.statusCode, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return nil
        }
    }

    /// Apakah item sudah punya data parsial di disk (untuk validasi resume).
    nonisolated static func hasPartialData(for item: DownloadItem) -> Bool {
        if item.downloadedBytes > 0 { return true }
        let fm = FileManager.default
        return fm.fileExists(atPath: item.destinationPath + ".aria2")
            || fm.fileExists(atPath: item.destinationPath + ".part")
    }

    /// Buang data parsial agar unduhan berikutnya benar-benar mulai dari nol.
    /// Diperlukan saat server mengubah file: menyisakan file lama akan membuat
    /// aria2 menyambung byte dari versi yang berbeda.
    nonisolated static func removePartialData(for item: DownloadItem) {
        let fm = FileManager.default
        for suffix in ["", ".aria2", ".part"] {
            let path = item.destinationPath + suffix
            if fm.fileExists(atPath: path) { try? fm.removeItem(atPath: path) }
        }
    }

    // MARK: - Kontrol

    /// Proses yt-dlp yang sedang berjalan per item + Task peluncurnya,
    /// agar pause/cancel media benar-benar menghentikan unduhan.
    private var mediaProcesses: [UUID: Process] = [:]
    private var mediaTasks: [UUID: Task<Void, Never>] = [:]
    /// Generasi peluncuran per item: catch dari task lama yang sudah digantikan
    /// relaunch (mis. restart slow mode) harus diabaikan.
    private var mediaGen: [UUID: Int] = [:]
    /// Waktu update UI terakhir per item media. yt-dlp mencetak progres sangat
    /// sering; menulis `items` tiap baris memicu render ulang seluruh daftar.
    private var lastMediaUIUpdate: [UUID: Date] = [:]
    /// Hitung gagal RPC beruntun per gid (untuk self-heal gid basi).
    private var rpcFailCount: [String: Int] = [:]
    /// Item yang checksum-nya sedang dihitung di latar belakang. Poll tidak
    /// boleh memulai verifikasi kedua untuk item yang sama.
    private var checksumPending: Set<UUID> = []
    /// Item yang sudah diverifikasi Cloudflare (satu kali per item).
    private var cfProbed: Set<UUID> = []
    /// Cegah poll bertumpukan (timer 0,5 dtk vs request RPC yang lebih lama).
    private var isPolling = false
    /// Retry otomatis untuk kegagalan jaringan/sementara per item.
    private var retryAttempts: [UUID: Int] = [:]
    private var retryTasks: [UUID: Task<Void, Never>] = [:]

    /// Hanya gagal sementara yang di-retry otomatis — 404/403/format tidak didukung
    /// tidak akan diulang terus-menerus.
    nonisolated static func isRetryableError(_ message: String) -> Bool {
        let m = message.lowercased()
        let permanent = ["404", "403", "401", "private video", "login required",
                         "unsupported url", "no video formats", "not found"]
        if permanent.contains(where: { m.contains($0) }) { return false }
        let temporary = ["timed out", "timeout", "network", "jaringan", "connection",
                         "rpc", "aria2", "temporary", "503", "502", "500", "429",
                         "reset by peer", "host unreachable"]
        return temporary.contains { m.contains($0) }
    }

    private func scheduleRetry(for id: UUID, error: String) {
        guard Self.isRetryableError(error) else { return }
        let attempt = (retryAttempts[id] ?? 0) + 1
        guard attempt <= settings.maxRetryAttempts else {
            retryAttempts.removeValue(forKey: id)
            retryTasks.removeValue(forKey: id)
            return
        }
        retryAttempts[id] = attempt
        retryTasks[id]?.cancel()
        retryTasks[id] = Task { @MainActor in
            // Backoff eksponensial berbatas (1, 2, 4, … maks 60 dtk) + jitter
            // agar banyak item yang gagal bersamaan tidak retry serempak.
            let base = min(60.0, pow(2.0, Double(attempt - 1)))
            let delay = UInt64((base + Double.random(in: 0...0.4) * base) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self.retryTasks.removeValue(forKey: id)
            self.requeue(id)
        }
    }

    func pause(_ item: DownloadItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        // Media (yt-dlp): tandai task dibatalkan lalu matikan prosesnya.
        // Handler terminasi akan resume-kontinuasi sehingga Task selesai dan
        // blok catch di launch() mengubah status jadi paused (tanpa error).
        if item.isMedia {
            mediaTasks[items[idx].id]?.cancel()
            if let proc = mediaProcesses[items[idx].id] {
                proc.terminate()
                mediaProcesses.removeValue(forKey: items[idx].id)
            }
            items[idx].status = .paused
            items[idx].speedBytesPerSec = 0
            save()
            return
        }
        items[idx].status = .paused
        items[idx].speedBytesPerSec = 0
        if let gid = items[idx].engineId {
            if URLSessionEngine.isEngineID(gid) {
                Task { try? await URLSessionEngine.shared.pause(engineId: gid) }
            } else {
                Task {
                    do { try await self.aria2.pause(engineId: gid) }
                    catch { Logger.log("pause \(gid): \(error)") }
                }
            }
        }
        save()
    }

    func resume(_ item: DownloadItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        retryTasks[item.id]?.cancel()
        retryTasks[item.id] = nil
        retryAttempts[item.id] = nil
        // aria2 yang masih punya gid hidup: lanjutkan langsung tanpa antre ulang.
        if !items[idx].isMedia, let gid = items[idx].engineId,
           items[idx].status == .paused || items[idx].status == .failed {
            items[idx].status = .downloading
            items[idx].errorMessage = nil
            save()
            Task {
                do {
                    if URLSessionEngine.isEngineID(gid) {
                        try await URLSessionEngine.shared.resume(engineId: gid)
                    } else {
                        try await self.aria2.resume(engineId: gid)
                    }
                } catch {
                    Logger.log("resume \(gid): \(error)")
                    mainRun { self.requeue(item.id) }
                }
            }
            return
        }
        requeue(items[idx].id)
    }

    /// Kembalikan item ke antrean untuk diluncurkan ulang.
    private func requeue(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        cancelPendingShutdown()
        retryTasks[id] = nil
        // Gid lama harus dibersihkan: kalau tidak, peluncuran ulang memakai
        // gid yang masih aktif dan aria2 mengunduh file yang sama dua kali.
        let staleGID = items[idx].engineId
        items[idx].engineId = nil
        items[idx].status = .queued
        items[idx].errorMessage = nil
        save()
        if let staleGID {
            // Batalkan dulu, baru isi slot antrean agar tidak ada dua unduhan
            // aktif menulis path yang sama.
            Task { @MainActor in
                if URLSessionEngine.isEngineID(staleGID) {
                    try? await URLSessionEngine.shared.cancel(engineId: staleGID)
                } else {
                    try? await self.aria2.cancel(engineId: staleGID)
                }
                self.launchNextIfNeeded()
            }
        } else {
            launchNextIfNeeded()
        }
    }

    /// Hapus satu unduhan dari daftar. `deleteFile: true` ikut menghapus
    /// berkas/folder hasil unduhan dari disk (dipindahkan ke Sampah).
    func cancel(_ item: DownloadItem, deleteFile: Bool = false) {
        cancel([item], deleteFiles: deleteFile)
    }

    /// Hapus banyak unduhan sekaligus (mode multi-pilih).
    /// - Parameter deleteFiles: true = hapus juga berkas di disk, false = cukup
    ///   hilangkan dari daftar dan biarkan berkasnya.
    func cancel(_ targets: [DownloadItem], deleteFiles: Bool, preserveHistory: Bool = false) {
        guard !targets.isEmpty else { return }
        var gidsToCancel: [String] = []
        var urlSessionGIDsToCancel: [String] = []
        var pathsToDelete: [String] = []
        var mediaProcessesToStop: [Process] = []
        for target in targets {
            guard let idx = items.firstIndex(where: { $0.id == target.id }) else { continue }
            probeTasks.removeValue(forKey: items[idx].id)?.cancel()
            retryTasks[items[idx].id]?.cancel()
            retryTasks.removeValue(forKey: items[idx].id)
            retryAttempts.removeValue(forKey: items[idx].id)
            // Bersihkan state per-item lain agar tidak menumpuk di sesi panjang.
            torrentPrepareTasks.removeValue(forKey: items[idx].id)?.cancel()
            checksumPending.remove(items[idx].id)
            cfProbed.remove(items[idx].id)
            if let gid = items[idx].engineId { rpcFailCount.removeValue(forKey: gid) }
            // Hentikan juga proses media yang masih hidup (sebelumnya bocor).
            mediaTasks[items[idx].id]?.cancel()
            mediaTasks.removeValue(forKey: items[idx].id)
            mediaGen.removeValue(forKey: items[idx].id)
            lastMediaUIUpdate.removeValue(forKey: items[idx].id)
            if let proc = mediaProcesses.removeValue(forKey: items[idx].id) {
                mediaProcessesToStop.append(proc)
            }
            if let gid = items[idx].engineId {
                if URLSessionEngine.isEngineID(gid) {
                    urlSessionGIDsToCancel.append(gid)
                } else {
                    gidsToCancel.append(gid)
                }
            }
            if deleteFiles { pathsToDelete.append(items[idx].destinationPath) }
            let removedID = items[idx].id
            KeychainStore.deleteItemHeaders(for: removedID)
            if !preserveHistory {
                let historyCount = history.count
                history.removeAll { $0.id == removedID }
                if history.count != historyCount { self.store.saveHistory(history) }
            }
            items.remove(at: idx)
        }
        save()
        launchNextIfNeeded()
        // Jangan hapus berkasSelagi aria2 masih menulis: tunggu cancel selesai,
        // baru pindahkan ke Sampah (mencegah file ter-recreate/terpotong).
        let gids = gidsToCancel
        let urlGids = urlSessionGIDsToCancel
        let paths = pathsToDelete
        let procs = mediaProcessesToStop
        if !gids.isEmpty || !urlGids.isEmpty || !paths.isEmpty || !procs.isEmpty {
            Task {
                // yt-dlp/ffmpeg bisa masih menulis file saat `terminate()`
                // dikirim. Tunggu benar-benar keluar sebelum menyentuh disk.
                await EngineProcessManager.shared.waitUntilTerminated(procs)
                for gid in gids { try? await self.aria2.cancel(engineId: gid) }
                for gid in urlGids { try? await URLSessionEngine.shared.cancel(engineId: gid) }
                if deleteFiles {
                    for path in paths { QueueManager.deleteFromDisk(path) }
                }
            }
        }
    }

    /// Aksi pasca unduhan: rapikan ke folder kategori, ekstrak arsip, buka file.
    /// Mengembalikan path akhir (bisa berubah bila dipindah).
    private func postProcess(_ file: URL, itemID: UUID) -> URL {
        var final = file
        if settings.organizeByCategory {
            let probe = DownloadItem(urlString: "", fileName: file.lastPathComponent,
                                     destinationPath: file.path)
            let folderName: String?
            switch probe.fileCategory {
            case .documents: folderName = "Documents"
            case .archives: folderName = "Archives"
            case .images: folderName = "Images"
            case .music: folderName = "Music"
            case .videos: folderName = "Movies"
            case .apps: folderName = "Applications"
            default: folderName = nil
            }
            if let folderName {
                let fm = FileManager.default
                let targetDir = (settings.downloadDirectory as NSString).appendingPathComponent(folderName)
                try? fm.createDirectory(atPath: targetDir, withIntermediateDirectories: true)
                var target = (targetDir as NSString).appendingPathComponent(file.lastPathComponent)
                var n = 1
                while fm.fileExists(atPath: target) {
                    let base = (file.deletingPathExtension().lastPathComponent)
                    let ext = file.pathExtension
                    target = (targetDir as NSString).appendingPathComponent(
                        ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
                    n += 1
                }
                do {
                    try fm.moveItem(at: final, to: URL(fileURLWithPath: target))
                    final = URL(fileURLWithPath: target)
                } catch {
                    Logger.log("organize gagal: \(error)")
                }
            }
        }
        if let idx = items.firstIndex(where: { $0.id == itemID }) {
            items[idx].destinationPath = final.path
            items[idx].fileName = final.lastPathComponent
        }
        if settings.autoUnarchiveCompleted {
            extractArchive(final, itemID: itemID)
        }
        if settings.autoOpenCompleted {
            DispatchQueue.main.async { NSWorkspace.shared.open(final) }
        }
        applyPostCompletionExtras(final)
        return final
    }

    /// Aksi pasca-selesai tambahan: tag Finder dan jalankan Shortcut pilihan.
    private func applyPostCompletionExtras(_ file: URL) {
        if settings.applyFinderTags {
            FinderTagging.apply(tags: FinderTagging.tags(for: file.lastPathComponent), to: file)
        }
        runPostCompletionShortcut(file)
    }

    /// Jalankan Shortcut (`shortcuts run <nama> -i <file>`) di latar belakang.
    /// Nama berasal dari pengguna dan diteruskan sebagai argumen proses,
    /// bukan lewat shell, jadi tidak ada injeksi perintah.
    private func runPostCompletionShortcut(_ file: URL) {
        let name = settings.postRunShortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let path = file.path
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["run", name, "-i", path]
            do {
                try process.run()
                Logger.log("Shortcut '\(name)' dijalankan")
            } catch {
                Logger.log("Shortcut '\(name)' gagal: \(error.localizedDescription)")
            }
        }
    }

    /// Kompatibilitas: panggil tanpa id item (hanya ekstrak, tanpa update UI).
    private func extractArchive(_ file: URL) {
        extractArchive(file, itemID: nil)
    }

    /// Ekstraksi otomatis memakai `ArchiveExtractor` yang memvalidasi entri
    /// sebelum menulis. Hasil dipindahkan ke folder unduhan dan `destinationPath`
    /// item ikut diperbarui bila ekstraksi berhasil.
    private func extractArchive(_ file: URL, itemID: UUID?) {
        guard ArchiveExtractor.isSupported(file) else { return }
        let displayName = file.lastPathComponent
        Task.detached { [weak self] in
            do {
                let extracted = try ArchiveExtractor.extract(
                    archive: file, into: file.deletingLastPathComponent())
                guard let final = extracted.first else { return }
                // Panggil method actor-isolated, bukan `MainActor.run` yang
                // menangkap weak self secara tidak aman dari task detached.
                await self?.applyExtractedResult(file: file, final: final,
                                                 itemID: itemID, displayName: displayName)
            } catch {
                Logger.log("ekstraksi \(displayName) gagal: \(error.localizedDescription)")
                await MainActor.run {
                    NotificationService.shared.notifyFailed(
                        fileName: displayName,
                        reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                }
            }
        }
    }

    private func applyExtractedResult(file: URL, final: URL, itemID: UUID?, displayName: String) {
        if let itemID, let idx = items.firstIndex(where: { $0.id == itemID }) {
            items[idx].destinationPath = final.path
            items[idx].fileName = final.lastPathComponent
        } else if let idx = items.firstIndex(where: {
            $0.destinationPath == file.path || $0.fileName == displayName
        }) {
            items[idx].destinationPath = final.path
            items[idx].fileName = final.lastPathComponent
        }
        save()
    }

    /// Pindahkan ke Sampah bila memungkinkan; jatuh ke hapus permanen kalau
    /// Trash tidak bisa dipakai (mis. volume eksternal / izin Reuters).
    nonisolated static func deleteFromDisk(_ path: String) {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return }
        var trash: NSURL?
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &trash)
        } catch {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    func retry(_ item: DownloadItem) { resume(item) }

    func pauseAll() { items.filter { $0.status == .downloading || $0.status == .queued }.forEach { pause($0) } }
    func resumeAll() { items.filter { $0.status == .paused || $0.status == .failed }.forEach { resume($0) } }
    /// Coba ulang semua unduhan yang gagal sekaligus (upgrade UX).
    func retryAllFailed() { items.filter { $0.status == .failed }.forEach { retry($0) } }
    func clearCompleted(deleteFiles: Bool = false) {
        // Item selesai sudah diarsipkan ke history; jangan ikut menghapus arsip.
        cancel(items.filter { $0.status == .completed }, deleteFiles: deleteFiles,
               preserveHistory: true)
    }

    /// Reset seluruh antrean (bukan hanya yang selesai).
    func resetAll(deleteFiles: Bool) {
        cancel(items, deleteFiles: deleteFiles)
        speedHistory.removeAll()
        save()
    }

    // MARK: - Scheduler

    private func launchNextIfNeeded() {
        // Video/audio memakai yt-dlp dan TIDAK bergantung pada aria2. Sebelum
        // hardening, guard `aria2.isRunning` memblokir SEMUA item — termasuk
        // video — sehingga antrean media tetap "queued" ketika aria2 gagal.
        func needsAria2(_ item: DownloadItem) -> Bool {
            if item.kind == .video || item.kind == .audio { return false }
            // HTTP(S) yang diarahkan ke URLSession tidak butuh aria2.
            if item.kind == .http, settings.useURLSessionEngine {
                let scheme = URL(string: item.urlString)?.scheme?.lowercased() ?? ""
                if scheme == "http" || scheme == "https" { return false }
            }
            return true
        }
        let aria2Ready = aria2.isRunning
        // Jangan spawn ulang saat mesin sudah gagal: `scheduleEngineRetry`
        // mengatur backoff, dan percobaan tiap poll (0,5 dtk) hanya membuat
        // proses aria2c dicoba berulang-ulang tanpa henti.
        if !aria2Ready, engineHealth != .failed, engineHealth != .starting,
           items.contains(where: { $0.status == .queued && needsAria2($0) }) {
            Task { await start() }
        }
        let maxC = effectiveMaxConcurrentDownloads
        while runningCount < maxC {
            // Prioritas lebih dulu, lalu yang paling lama menunggu.
            // Item terjadwal baru dipilih setelah waktunya tiba.
            let candidates = items.indices.filter {
                guard items[$0].status == .queued,
                      items[$0].startAt == nil || items[$0].startAt! <= Date() else { return false }
                return aria2Ready || !needsAria2(items[$0])
            }
            guard let idx = candidates.min(by: {
                let a = items[$0], b = items[$1]
                if a.priority != b.priority { return a.priority < b.priority }
                return a.createdAt < b.createdAt
            }) else { break }
            launch(items[idx])
        }
    }

    // MARK: - Perbarui link kedaluwarsa

    /// Item yang sedang diperbarui link-nya (sheet di UI). nil = sheet tertutup.
    @Published var linkRefreshTarget: DownloadItem?

    func beginLinkRefresh(_ item: DownloadItem) { linkRefreshTarget = item }
    func cancelLinkRefresh() { linkRefreshTarget = nil }

    /// Ganti URL item tanpa membuang data parsial. Validasi ETag/Last-Modified
    /// saat peluncuran berikutnya memastikan URL baru menunjuk file yang sama;
    /// kalau berbeda, unduhan dimulai ulang alih-alih mencampur dua versi.
    func refreshLink(_ item: DownloadItem, newURL: String) {
        defer { linkRefreshTarget = nil }
        guard let url = try? validatedHTTPURLString(newURL),
              let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let oldGID = items[idx].engineId
        // Cookie/Authorization milik host lama tidak boleh ikut ke host baru.
        let oldHost = URL(string: items[idx].urlString)?.host?.lowercased()
        let newHost = URL(string: url)?.host?.lowercased()
        if oldHost != newHost {
            items[idx].headers = [:]
            items[idx].hasStoredSecrets = false
            KeychainStore.deleteItemHeaders(for: items[idx].id)
            Logger.log("link pindah host: header per-item dibuang")
        }
        items[idx].urlString = url
        items[idx].engineId = nil
        items[idx].errorMessage = nil
        items[idx].status = .paused
        // acceptsRanges milik URL lama tidak berlaku; probe ulang saat launch.
        items[idx].acceptsRanges = nil
        let updated = items[idx]
        save()
        Logger.log("link diperbarui: \(updated.fileName)")
        Task { @MainActor in
            if let oldGID { try? await self.aria2.cancel(engineId: oldGID) }
            self.resume(updated)
        }
    }

    /// Ubah prioritas antrean (0 tinggi, 1 normal, 2 rendah).
    func setPriority(_ targets: [DownloadItem], priority: Int) {
        let ids = Set(targets.map { $0.id })
        let value = max(0, min(2, priority))
        for i in items.indices where ids.contains(items[i].id) { items[i].priority = value }
        save()
        launchNextIfNeeded()
    }

    /// Pindahkan item ke sebelum item lain (drag-reorder).
    func move(_ item: DownloadItem, before target: DownloadItem) {
        guard let from = items.firstIndex(where: { $0.id == item.id }),
              let targetIndex = items.firstIndex(where: { $0.id == target.id }),
              from != targetIndex else { return }
        let moved = items.remove(at: from)
        let destination = items.firstIndex(where: { $0.id == target.id }) ?? items.count
        items.insert(moved, at: destination == items.count ? items.count : destination)
        save()
    }

    /// Jadwalkan mulai unduhan (nil = mulai segera).
    func schedule(_ item: DownloadItem, at date: Date?) {
        schedule([item], at: date)
    }

    func schedule(_ targets: [DownloadItem], at date: Date?) {
        let ids = Set(targets.map { $0.id })
        for i in items.indices where ids.contains(items[i].id) { items[i].startAt = date }
        if date == nil { launchNextIfNeeded() }
        save()
    }

    /// Batas kecepatan per item (0 = pakai batas global/reset).
    func setSpeedLimit(_ item: DownloadItem, kbps: Int) {
        setSpeedLimit([item], kbps: kbps)
    }

    func setSpeedLimit(_ targets: [DownloadItem], kbps: Int) {
        let ids = Set(targets.map { $0.id })
        let limit = max(0, kbps)
        // Idempoten: UI memanggil ini per ketikan; jangan tulis disk & RPC
        // berulang bila nilainya sama.
        guard items.contains(where: { ids.contains($0.id) && $0.speedLimitKBps != limit }) else { return }
        var activeGids: [String] = []
        for i in items.indices where ids.contains(items[i].id) {
            items[i].speedLimitKBps = limit
            // URLSession tidak punya throttle per task; abaikan gid-nya.
            if let gid = items[i].engineId, !items[i].isMedia,
               !URLSessionEngine.isEngineID(gid) { activeGids.append(gid) }
        }
        save()
        let gids = activeGids
        Task {
            for gid in gids { try? await self.aria2.setSpeedLimit(engineId: gid, kbps: limit) }
        }
    }

    /// Checksum yang diharapkan untuk item baru (kosong/invalid = tidak diverifikasi).
    func setChecksum(_ targets: [DownloadItem], raw: String) {
        let value = ExpectedChecksum.parse(raw)?.hex
        let format = ExpectedChecksum.parse(raw)?.algorithm
        guard let value, let format else { return }
        let normalized = "\(format.rawValue):\(value)"
        let ids = Set(targets.map { $0.id })
        // Idempoten terhadap ketikan yang tidak mengubah nilai efektif.
        guard items.contains(where: { ids.contains($0.id) && $0.expectedChecksum != normalized }) else { return }
        for i in items.indices where ids.contains(items[i].id) {
            items[i].expectedChecksum = normalized
        }
        save()
    }

    /// Opsi media spesifik untuk item yang baru dibuat (tidak mengubah default).
    func applyMediaOptions(ids: [UUID], options: MediaOptions) {
        for id in ids {
            guard let idx = items.firstIndex(where: { $0.id == id }) else { continue }
            items[idx].mediaOptions = options
        }
        save()
    }

    private func launch(_ item: DownloadItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[idx].status = .downloading
        items[idx].speedBytesPerSec = 0
        items[idx].errorMessage = nil
        mediaTasks[item.id]?.cancel()
        mediaGen[item.id, default: 0] += 1
        let gen = mediaGen[item.id]!
        mediaTasks[item.id] = Task {
            do {
                if item.kind == .torrent {
                    try await launchTorrent(item: item)
                } else if item.kind == .video || item.kind == .audio {
                    try await launchMedia(item: item, gen: gen)
                } else {
                    try await launchHTTP(item: item)
                }
            } catch {
                // Gagal 403 pada link HTTP biasa: verifikasi dulu apakah ini
                // tantangan Cloudflare agar pesannya spesifik (bukan sekadar login).
                var friendly = friendlyErrorMessage(error.localizedDescription)
                if item.kind == .http && looksLikeAccessDenied(error.localizedDescription),
                   await self.probeCloudflare(item: item) {
                    friendly = NSLocalizedString("err.cloudflare", value: "Situs memverifikasi browser (Cloudflare). Buka link di browser sampai verifikasi selesai, lalu BATAL unduhan di browser (cookie tetap tersimpan) dan kirim ulang dari sini — cookie & User-Agent terbaru ikut terbawa.", comment: "")
                }
                let finalMessage = friendly
                mainRun {
                    guard let j = self.items.firstIndex(where: { $0.id == item.id }) else { return }
                    // Task lama yang sudah digantikan relaunch (restart slow mode /
                    // pause-resume cepat): abaikan agar tidak menimpa status baru.
                    guard self.mediaGen[item.id] == gen else { return }
                    // Dibatalkan via pause/cancel: jadikan paused diam-diam, bukan gagal.
                    if Task.isCancelled || self.mediaTasks[item.id]?.isCancelled == true {
                        self.items[j].status = .paused
                        self.items[j].speedBytesPerSec = 0
                        self.save()
                        return
                    }
                    self.items[j].status = .failed
                    self.items[j].errorMessage = finalMessage
                    NotificationService.shared.notifyFailed(fileName: self.items[j].fileName, reason: self.items[j].errorMessage ?? "")
                    self.scheduleRetry(for: item.id, error: finalMessage)
                    self.save()
                    self.launchNextIfNeeded()
                }
            }
            if mediaGen[item.id] == gen { mediaTasks.removeValue(forKey: item.id) }
        }
    }

    /// UA browser desktop: banyak CDN menolak UA bot generik (aria2/...).
    static let defaultUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    /// Gabung header item dengan default Pengaturan → Jaringan
    /// (item menang bila kunci sama).
    private func effectiveHeaders(for item: DownloadItem) -> [String: String] {
        // Case-insensitive untuk semua penggabungan: nama header HTTP tidak
        // peka huruf, Dictionary Swift iya.
        var h = HTTPHeaderSet(item.headers)
        if !h.contains("user-agent") { h.set("User-Agent", QueueManager.defaultUserAgent) }
        let sc = settings.cookies.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sc.isEmpty {
            let existing = h.get("cookie") ?? ""
            h.set("Cookie", [existing, sc].filter { !$0.isEmpty }.joined(separator: "; "))
        }
        if !settings.httpUsername.isEmpty, !h.contains("authorization") {
            let cred = Data("\(settings.httpUsername):\(settings.httpPassword)".utf8).base64EncodedString()
            h.set("Authorization", "Basic \(cred)")
        }
        // Item menang bila kunci sama (case-insensitive).
        for (k, v) in settings.customHeaders where !h.contains(k) { h.set(k, v) }
        return h.dictionary
    }

    private func launchHTTP(item: DownloadItem) async throws {
        // Tunggu probe (single flight, instan bila sudah selesai) lalu pakai
        // nama/ukuran final agar `out` aria2 tepat (mis. nama asli GDrive).
        if let probe = probeTasks[item.id] {
            let info = await probe.value
            mainRun {
                self.applyProbeInfo(info, to: item.id, allowRename: true)
                self.probeTasks.removeValue(forKey: item.id)
            }
        }
        guard var fresh = mainRun({ self.items.first(where: { $0.id == item.id }) }) else {
            _ = mainRun { self.probeTasks.removeValue(forKey: item.id) }
            return
        }
        let dir = (fresh.destinationPath as NSString).deletingLastPathComponent
        // Folder kategori/domain mungkin belum ada.
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        // Validasi resume: bila sudah ada data parsial, cek ETag/Last-Modified
        // server. File yang berubah versi tidak boleh disambung (hasil campur).
        if Self.hasPartialData(for: fresh), settings.validateResume {
            let headers = effectiveHeaders(for: fresh)
            let info = await probeHEADInfo(urlString: fresh.urlString, headers: headers)
            let decision = resumeDecision(
                storedETag: fresh.remoteETag, storedLastModified: fresh.remoteLastModified,
                newETag: info.etag, newLastModified: info.lastModified,
                acceptsRanges: info.acceptsRanges, hasPartialData: true)
            if case .restart(let reason) = decision {
                Self.removePartialData(for: fresh)
                fresh.downloadedBytes = 0
                Logger.log("resume dibatalkan (\(reason)): \(fresh.fileName)")
            }
            mainRun {
                guard let idx = self.items.firstIndex(where: { $0.id == item.id }) else { return }
                if case .restart(let reason) = decision {
                    self.items[idx].downloadedBytes = 0
                    self.items[idx].phaseDescription = String(
                        format: NSLocalizedString("resume.restart",
                        value: "File di server berubah (%@) — diunduh ulang dari awal.", comment: ""), reason)
                }
                if let etag = info.etag { self.items[idx].remoteETag = etag }
                if let modified = info.lastModified { self.items[idx].remoteLastModified = modified }
                if let ranges = info.acceptsRanges { self.items[idx].acceptsRanges = ranges }
                if let warning = info.certificateWarning { self.items[idx].securityWarning = warning }
                self.save()
            }
        }

        let remaining = max(0, fresh.totalBytes - fresh.downloadedBytes)
        if !hasEnoughDiskSpace(available: availableDiskSpace(atPath: dir), required: remaining) {
            throw EngineError.userFriendly(NSLocalizedString("err.diskfull", value: "Disk penuh. Bebaskan ruang lalu coba lagi.", comment: ""))
        }
        // HTTP(S) bisa memakai URLSession (HTTP/2–3) bila diaktifkan. FTP/SFTP
        // dan torrent tetap aria2.
        let scheme = URL(string: fresh.urlString)?.scheme?.lowercased() ?? ""
        let usesURLSession = settings.useURLSessionEngine
            && (scheme == "http" || scheme == "https")
        let gid: String
        if usesURLSession {
            gid = try await URLSessionEngine.shared.add(
                urlString: fresh.urlString,
                fileName: (fresh.destinationPath as NSString).lastPathComponent,
                destinationDirectory: dir,
                segments: 1,
                headers: effectiveHeaders(for: fresh),
                checksum: ExpectedChecksum.parse(fresh.expectedChecksum),
                minSplitSize: 0,
                mirrors: fresh.mirrorURLs
            )
        } else {
            try await aria2.ensureRunning(settings: settings)
            // Segmentasi dinamis: file kecil tidak perlu 16 koneksi; server tanpa
            // dukungan Range otomatis jatuh ke satu koneksi.
            let requestedSegments = fresh.acceptsRanges == false ? 1 : settings.segmentsPerDownload
            let tuning = dynamicSegmentation(totalBytes: fresh.totalBytes, requested: requestedSegments)
            gid = try await aria2.add(
                urlString: fresh.urlString,
                fileName: (fresh.destinationPath as NSString).lastPathComponent,
                destinationDirectory: dir,
                segments: tuning.segments,
                headers: effectiveHeaders(for: fresh),
                checksum: ExpectedChecksum.parse(fresh.expectedChecksum),
                minSplitSize: tuning.minSplitSize,
                mirrors: fresh.mirrorURLs
            )
        }
        mainRun {
            if let idx = self.items.firstIndex(where: { $0.id == item.id }) {
                self.items[idx].engineId = gid
                self.save()
            }
        }
        // Throttle per item tidak tersedia di URLSession.
        if fresh.speedLimitKBps > 0 && !usesURLSession {
            try? await aria2.setSpeedLimit(engineId: gid, kbps: fresh.speedLimitKBps)
        }
    }

    private func launchTorrent(item: DownloadItem) async throws {
        try await aria2.ensureRunning(settings: settings)
        // Torrent yang sudah disiapkan lewat pemilih file punya gid (paused di
        // aria2). Lanjutkan gid itu alih-alih menambah torrent baru.
        if let gid = item.engineId {
            if let selected = item.selectedTorrentFileIndexes, !selected.isEmpty {
                try? await aria2.setSelectedFiles(engineId: gid, indexes: selected)
            }
            try await aria2.resume(engineId: gid)
            return
        }
        let selected = item.selectedTorrentFileIndexes
        let gid: String
        let dlLimit = settings.torrentDownloadLimitKBps
        if item.urlString.lowercased().hasPrefix("magnet:") {
            gid = try await aria2.addTorrent(source: .magnet(item.urlString),
                                            destinationDirectory: (item.destinationPath as NSString).deletingLastPathComponent,
                                            selectedIndexes: selected, downloadLimitKBps: dlLimit)
        } else if let fileURL = URL(string: item.urlString), fileURL.isFileURL {
            gid = try await aria2.addTorrent(source: .torrentFile(fileURL),
                                            destinationDirectory: (item.destinationPath as NSString).deletingLastPathComponent,
                                            selectedIndexes: selected, downloadLimitKBps: dlLimit)
        } else {
            // URL .torrent jarak jauh: unduh dulu file-nya lalu addTorrent.
            guard let remoteURL = URL(string: item.urlString),
                  ["http", "https", "ftp"].contains(remoteURL.scheme?.lowercased() ?? "") else {
                throw EngineError.invalidURL
            }
            var request = URLRequest(url: remoteURL)
            request.timeoutInterval = 20
            for (k, v) in effectiveHeaders(for: item) { request.setValue(v, forHTTPHeaderField: k) }
            let (tmp, _) = try await Self.downloadTemporary(request)
            gid = try await aria2.addTorrent(source: .torrentFile(tmp),
                                            destinationDirectory: (item.destinationPath as NSString).deletingLastPathComponent,
                                            selectedIndexes: selected, downloadLimitKBps: dlLimit)
        }
        mainRun {
            if let idx = self.items.firstIndex(where: { $0.id == item.id }) {
                self.items[idx].engineId = gid
                self.save()
            }
        }
    }

    private func launchMedia(item: DownloadItem, gen: Int) async throws {
        // Opsi per item mengalahkan default global — pilihan di sheet Tambah
        // tidak lagi mengubah default untuk unduhan berikutnya.
        var opts = item.mediaOptions ?? MediaOptions()
        if item.mediaOptions == nil {
            opts.quality = settings.defaultQuality
            opts.container = settings.defaultContainer
            opts.videoCodec = settings.defaultVideoCodec
            opts.audioFormat = settings.defaultAudioFormat
            opts.audioOnly = settings.defaultAudioOnly
            opts.embedSubtitle = settings.defaultEmbedSubtitle
        }
        let subtitleLangs = item.mediaOptions?.subtitleLangs ?? settings.defaultSubtitleLangs
        let dir = (item.destinationPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { mediaProcesses.removeValue(forKey: item.id) }
        // URL yang sama bisa ada lebih dari sekali di antrean. Nama hasil media
        // ditentukan yt-dlp dari judul, jadi dua proses akan menulis `.part` yang
        // sama dan salah satunya gagal dengan "Unable to rename file". Beri
        // pembeda nomor urut agar setiap item punya nama sendiri.
        let sameURLCount = items.filter { $0.id != item.id && $0.urlString == item.urlString }.count
        let outputSuffix = sameURLCount == 0 ? "" : " (\(sameURLCount + 1))"
        let mediaItemID = item.id
        let file = try await MediaEngine.shared.download(
            urlString: item.urlString, options: opts, destinationDirectory: dir,
            subtitleLangs: subtitleLangs,
            includeVideoIDInFilename: settings.includeVideoIDInFilename,
            outputSuffix: outputSuffix,
            limitRateKBps: slowMode ? 1 : (item.speedLimitKBps > 0
                ? item.speedLimitKBps : (settings.globalSpeedLimitKBps > 0 ? settings.globalSpeedLimitKBps : nil)),
            headers: effectiveHeaders(for: item),
            cookiesFromBrowser: settings.cookiesFromBrowser,
            proxy: settings.proxyEnabled ? settings.proxyAddress : nil,
            processHandler: { @Sendable [weak self] proc in
                // Process bukan Sendable; bungkus dan pindahkan ke MainActor
                // sebelum menyentuh state QueueManager.
                let box = UncheckedBox(proc)
                let owner = self
                Task { @MainActor in owner?.mediaProcesses[mediaItemID] = box.value }
            }
        ) { @Sendable [weak self] downloaded, total, speed, phase in
            guard let strongSelf = self else { return }
            DispatchQueue.main.async {
                guard strongSelf.mediaGen[mediaItemID] == gen,
                      let idx = strongSelf.items.firstIndex(where: { $0.id == mediaItemID }),
                      strongSelf.items[idx].status == .downloading else { return }
                // Throttle ~5 Hz: progres tetap mulus, main thread tidak banjir.
                let now = Date()
                if now.timeIntervalSince(strongSelf.lastMediaUIUpdate[mediaItemID] ?? .distantPast) < 0.2 {
                    return
                }
                strongSelf.lastMediaUIUpdate[mediaItemID] = now
                // Satu assignment per tick: setiap mutasi elemen @Published
                // memicu notifikasi dan render ulang seluruh daftar.
                var updated = strongSelf.items[idx]
                updated.totalBytes = total
                updated.downloadedBytes = downloaded
                updated.speedBytesPerSec = speed
                updated.phaseDescription = phase
                if total > 0 && speed > 0 {
                    let remain = max(0, total - downloaded)
                    updated.etaSeconds = remain / speed
                }
                strongSelf.items[idx] = updated
                // Simpan berkala agar progres video tidak hilang bila app ditutup
                if now.timeIntervalSince(strongSelf.lastProgressSave) > 2 {
                    strongSelf.lastProgressSave = now
                    strongSelf.save()
                }
            }
        }
        // Hash file besar TIDAK boleh di MainActor: untuk file GB ini membekukan
        // UI bermenit-menit. Hanya dijalankan bila checksum memang diminta.
        let checksum: ChecksumOutcome
        if ExpectedChecksum.parse(item.expectedChecksum) == nil {
            checksum = .ok
        } else {
            checksum = await Self.verifyChecksumOffMain(path: file.path,
                                                        expectedRaw: item.expectedChecksum)
        }
        guard !Task.isCancelled else { return }
        mainRun {
            guard let idx = self.items.firstIndex(where: { $0.id == item.id }) else { return }
            // Guard generasi: pause/cancel/relaunch yang selesai lebih dulu
            // tidak boleh mengubah item yang sudah digantikan (fix resurrect).
            guard self.mediaGen[item.id] == gen,
                  self.mediaTasks[item.id]?.isCancelled != true else { return }
            var checksumNote: String?
            switch checksum {
            case .mismatch(let mismatch):
                self.items[idx].status = .failed
                self.items[idx].errorMessage = mismatch
                NotificationService.shared.notifyFailed(fileName: item.fileName, reason: mismatch)
                self.save()
                self.launchNextIfNeeded()
                return
            case .unreadable(let note):
                // File tetap disimpan; hanya tandai belum terverifikasi.
                checksumNote = note
            case .ok:
                break
            }
            self.items[idx].status = .completed
            self.items[idx].phaseDescription = checksumNote
            self.items[idx].completedAt = Date()
            self.retryAttempts[item.id] = nil
            self.lastMediaUIUpdate.removeValue(forKey: item.id)
            self.cfProbed.remove(item.id)
            let finalFile = self.postProcess(file, itemID: item.id)
            self.items[idx].destinationPath = finalFile.path
            self.items[idx].fileName = finalFile.lastPathComponent
            NotificationService.shared.notifyCompleted(fileName: finalFile.lastPathComponent, fileURL: finalFile)
            self.save()
            self.archiveToHistory(self.items[idx])
            self.updateDockBadge()
            self.maybeScheduleShutdown()
            self.launchNextIfNeeded()
        }
    }

    // MARK: - Polling

    private func startPolling() {
        // Timer harus dijadwalkan di main runloop; start() bisa dipanggil dari thread background.
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.pollTimer?.invalidate()
            self.pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                Task { @MainActor in self.pollOnce() }
            }
        }
    }

    @MainActor private func pollOnce() {
        guard !isPolling else { return }
        isPolling = true
        Task { @MainActor in
            defer { self.isPolling = false }
            // Selama pengguna men-drag, jangan tulis `items`. Setiap tulis
            // memicu render ulang seluruh daftar dan membuat drag tersendat.
            guard !UiFreeze.shared.isFrozen else { return }
            var changed = false
            // Promosikan item terjadwal yang sudah tiba ke antrean aktif.
            for i in items.indices where items[i].status == .queued {
                if let start = items[i].startAt, start <= Date() {
                    items[i].startAt = nil
                    changed = true
                }
            }
            let pollTargets = items.filter {
                ($0.status == .downloading || $0.status == .seeding)
                    && $0.engineId != nil && $0.kind != .video && $0.kind != .audio
            }
            // Satu RPC `system.multicall` untuk semua item aktif (bukan satu
            // RPC per item tiap 0,5 dtk). Gagal → fallback per item.
            var batchStatuses: [String: EngineStatus] = [:]
            let activeGIDs = pollTargets.compactMap { $0.engineId }
            // Hanya gid aria2 yang bisa di-batch; gid URLSession diambil lokal.
            let ariaGIDs = activeGIDs.filter { !URLSessionEngine.isEngineID($0) }
            if ariaGIDs.count > 1 {
                batchStatuses = (try? await aria2.statusBatch(engineIds: ariaGIDs)) ?? [:]
            }
            for item in pollTargets {
                do {
                    guard let gid = item.engineId else { continue }
                    let st: EngineStatus
                    if URLSessionEngine.isEngineID(gid) {
                        guard let single = try await URLSessionEngine.shared.status(engineId: gid) else {
                            throw EngineError.rpcFailed("Status URLSession kosong.")
                        }
                        st = single
                    } else if let batched = batchStatuses[gid] {
                        st = batched
                    } else {
                        guard let single = try await aria2.status(engineId: gid) else {
                            // Respons RPC bukan dictionary: perlakukan seperti error,
                            // kalau tidak item macet selamanya dengan gid basi.
                            throw EngineError.rpcFailed("Status aria2 kosong.")
                        }
                        st = single
                    }
                    self.rpcFailCount.removeValue(forKey: gid)
                        mainRun {
                            guard let idx = self.items.firstIndex(where: { $0.id == item.id }),
                                  self.items[idx].engineId == gid,
                                  self.items[idx].status == .downloading || self.items[idx].status == .seeding else { return }
                            // Satu assignment: tiap mutasi elemen @Published
                            // memicu render ulang seluruh daftar.
                            var updated = self.items[idx]
                            updated.totalBytes = st.totalBytes
                            updated.downloadedBytes = st.downloadedBytes
                            updated.speedBytesPerSec = st.speedBytesPerSec
                            updated.etaSeconds = st.etaSeconds
                            updated.numSeeds = st.numSeeds
                            updated.numPeers = st.numPeers
                            updated.uploadSpeed = st.uploadSpeed
                            // Rasio memakai total kumulatif, bukan sampel
                            // kecepatan sesaat (yang bisa 0 saat seeding).
                            if st.downloadLength > 0 {
                                updated.ratio = Double(st.uploadLength) / Double(st.downloadLength)
                            }
                            self.items[idx] = updated
                            // Tunjuk hasil yang sebenarnya. Torrent magnets diberi nama
                            // sementara "magnet-xxxx"; nama asli baru diketahui
                            // setelah metadata masuk. Lewati pseudo-file metadata
                            // aria2 ("[METADATA]...").
                            if self.items[idx].isTorrent,
                               let real = st.filePaths.first(where: { !$0.hasPrefix("[METADATA]") }) {
                                let final = st.isMultiFileTorrent
                                    ? (real as NSString).deletingLastPathComponent
                                    : real
                                if final != self.items[idx].destinationPath {
                                    self.items[idx].destinationPath = final
                                    self.items[idx].fileName =
                                        DownloadItem.sanitizedFileName((final as NSString).lastPathComponent)
                                }
                            }
                            // Magnet: aria2 lebih dulu mengunduh metadata
                            // (.torrent) dan melaporkan unduhan itu `complete`,
                            // lalu MEMINDAHKAN isi ke gid baru. Tanpa ini item
                            // ditandai selesai pada ukuran metadata dan unduhan
                            // isi yang sebenarnya jadi tidak pernah dilacak.
                            if let next = st.followsGid {
                                self.items[idx].engineId = next
                                self.rpcFailCount.removeValue(forKey: next)
                                self.items[idx].phaseDescription = nil
                                // Gid metadata lama sudah tidak dipakai.
                                Task { await self.aria2.discard(engineId: gid) }
                            } else if self.items[idx].isTorrent, st.isSeeder, !st.isComplete {
                                // aria2 melaporkan status `active` + seeder=true
                                // selama seeding; tanpa cabang ini UI tetap
                                // menampilkan "mengunduh" sampai rasio habis.
                                if self.items[idx].status != .seeding {
                                    self.items[idx].status = .seeding
                                    self.items[idx].phaseDescription = NSLocalizedString(
                                        "torrent.seeding",
                                        value: "Seeding hingga rasio tercapai…",
                                        comment: "")
                                    Logger.log("torrent \(self.items[idx].fileName) mulai seeding")
                                }
                            } else if self.items[idx].isTorrent,
                                      !st.isComplete,
                                      st.totalBytes == 0,
                                      self.items[idx].status == .downloading {
                                // Magnet belum dapat metadata: total masih 0, jadi
                                // progres akan 0% — beri tahu agar tidak terlihat
                                // macet tanpa sebab.
                                self.items[idx].phaseDescription = NSLocalizedString(
                                    "torrent.metadata",
                                    value: "Mengambil metadata torrent…",
                                    comment: "")
                            } else if st.isComplete {
                                // Torrent: unduhan selesai ≠ selesai total. Tetap
                                // seeding sampai rasio yang diinginkan tercapai.
                                if self.items[idx].isTorrent,
                                   self.settings.torrentSeedRatioLimit > 0,
                                   self.items[idx].ratio < self.settings.torrentSeedRatioLimit {
                                    if self.items[idx].status != .seeding {
                                        self.items[idx].status = .seeding
                                        self.items[idx].phaseDescription = NSLocalizedString(
                                            "torrent.seeding",
                                            value: "Seeding hingga rasio tercapai…",
                                            comment: "")
                                        Logger.log("torrent \(self.items[idx].fileName) mulai seeding")
                                    }
                                } else {
                                let donePath = self.items[idx].destinationPath
                                let doneName = self.items[idx].fileName
                                if !self.items[idx].isMedia && QueueManager.isHTMLInterstitial(path: donePath, fileName: doneName) {
                                    // Server mengembalikan halaman (login/konfirmasi/
                                    // verifikasi), bukan file — hapus sampahnya,
                                    // tandai gagal dengan penyebab yang tepat.
                                    let isCF = QueueManager.savedFileIsCloudflareChallenge(path: donePath)
                                    try? FileManager.default.removeItem(atPath: donePath)
                                    self.items[idx].status = .failed
                                    self.items[idx].errorMessage = isCF
                                        ? NSLocalizedString("err.cloudflare", value: "Situs memverifikasi browser (Cloudflare). Buka link di browser sampai verifikasi selesai, lalu BATAL unduhan di browser (cookie tetap tersimpan) dan kirim ulang dari sini — cookie & User-Agent terbaru ikut terbawa.", comment: "")
                                        : NSLocalizedString("err.interstitial", value: "Server mengembalikan halaman web, bukan file (kemungkinan butuh login/konfirmasi). Coba kirim ulang dari browser yang sudah login.", comment: "")
                                    NotificationService.shared.notifyFailed(fileName: doneName, reason: self.items[idx].errorMessage ?? "")
                                    self.discardEngineResult(at: idx)
                                } else {
                                    // Hash di luar MainActor; item tetap
                                    // berstatus downloading sampai selesai.
                                    self.startCompletionVerification(
                                        itemID: item.id, path: donePath, fileName: doneName)
                                }
                                } // tutup cabang selesai (non-seeding)
                            } else if let err = st.errorMessage {
                                self.items[idx].status = .failed
                                self.items[idx].errorMessage = friendlyErrorMessage(err)
                                NotificationService.shared.notifyFailed(fileName: self.items[idx].fileName, reason: self.items[idx].errorMessage ?? "")
                                self.discardEngineResult(at: idx)
                                // Penolakan akses (403/401/…) bisa berupa tantangan
                                // Cloudflare — verifikasi sekali per item lalu
                                // ganti pesannya dengan langkah yang konkret.
                                if self.items[idx].kind == .http,
                                   !self.cfProbed.contains(item.id),
                                   looksLikeAccessDenied(err) {
                                    self.cfProbed.insert(item.id)
                                    let failedID = item.id
                                    Task { [weak self] in
                                        guard let self = self,
                                              await self.probeCloudflare(item: item) else { return }
                                        mainRun {
                                            guard let j = self.items.firstIndex(where: { $0.id == failedID }),
                                                  self.items[j].status == .failed else { return }
                                            self.items[j].errorMessage = NSLocalizedString("err.cloudflare", value: "Situs memverifikasi browser (Cloudflare). Buka link di browser sampai verifikasi selesai, lalu BATAL unduhan di browser (cookie tetap tersimpan) dan kirim ulang dari sini — cookie & User-Agent terbaru ikut terbawa.", comment: "")
                                            self.save()
                                        }
                                    }
                                }
                            }
                        }
                    changed = true
                } catch {
                    Logger.log("poll \(item.fileName): \(error)")
                    // Gid basi (mis. aria2 restart): beri kesempatan 10x gagal (~5 dtk),
                    // lalu antre ulang agar diunduh fresh.
                    if let gid = item.engineId {
                        let n = (self.rpcFailCount[gid] ?? 0) + 1
                        self.rpcFailCount[gid] = n
                        if n > 10 {
                            self.rpcFailCount.removeValue(forKey: gid)
                            mainRun {
                                guard let idx = self.items.firstIndex(where: { $0.id == item.id }) else { return }
                                self.items[idx].engineId = nil
                                self.requeue(item.id)
                            }
                        }
                    }
                }
            }
            if changed {
                mainRun {
                    self.save()
                    self.launchNextIfNeeded()
                    self.maybeScheduleShutdown()
                }
            }
            // Satu sampel tiap 0,5 detik untuk semua mesin, termasuk ketika
            // hanya yt-dlp yang aktif. Tetap bersihkan Dock saat jeda/batal.
            let active = items.filter { $0.status == .downloading }
            recordSpeedSample(active)
            updateDockBadge(active: active)
        }
    }

    // MARK: - Finalisasi setelah checksum (di luar MainActor)

    /// Mulai verifikasi checksum untuk item yang mesinnya sudah selesai.
    /// Bila tidak ada checksum yang diminta, langsung finalisasi tanpa hash.
    private func startCompletionVerification(itemID: UUID, path: String, fileName: String) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        let expected = items[idx].expectedChecksum
        guard ExpectedChecksum.parse(expected) != nil else {
            finishVerifiedDownload(itemID: itemID, path: path, fileName: fileName, checksum: .ok)
            return
        }
        guard !checksumPending.contains(itemID) else { return }
        checksumPending.insert(itemID)
        items[idx].phaseDescription = NSLocalizedString(
            "phase.checksum", value: "Memverifikasi checksum…", comment: "")
        save()
        Task { [weak self] in
            let outcome = await Self.verifyChecksumOffMain(path: path, expectedRaw: expected)
            await MainActor.run {
                guard let self else { return }
                self.finishVerifiedDownload(itemID: itemID, path: path,
                                            fileName: fileName, checksum: outcome)
            }
        }
    }

    /// Terapkan hasil verifikasi: gagal (hapus file), atau selesai + pasca-proses.
    private func finishVerifiedDownload(itemID: UUID, path: String, fileName: String,
                                        checksum: ChecksumOutcome) {
        checksumPending.remove(itemID)
        cfProbed.remove(itemID)
        // `.seeding` juga valid: torrent yang sudah berhenti seeding harus
        // bisa difinalisasi (dulu status seeding membuatnya macet selamanya).
        guard let idx = items.firstIndex(where: { $0.id == itemID }),
              items[idx].status == .downloading || items[idx].status == .seeding else { return }
        if case .mismatch(let mismatch) = checksum {
            try? FileManager.default.removeItem(atPath: path)
            items[idx].status = .failed
            items[idx].errorMessage = mismatch
            discardEngineResult(at: idx)
            NotificationService.shared.notifyFailed(fileName: fileName, reason: mismatch)
            save()
            launchNextIfNeeded()
            return
        }
        items[idx].status = .completed
        items[idx].completedAt = Date()
        items[idx].phaseDescription = nil
        if case .unreadable(let note) = checksum { items[idx].phaseDescription = note }
        retryAttempts[itemID] = nil
        let finalFile = postProcess(URL(fileURLWithPath: path), itemID: itemID)
        items[idx].destinationPath = finalFile.path
        items[idx].fileName = finalFile.lastPathComponent
        discardEngineResult(at: idx)
        NotificationService.shared.notifyCompleted(fileName: finalFile.lastPathComponent,
                                                   fileURL: finalFile)
        save()
        archiveToHistory(items[idx])
        updateDockBadge()
        maybeScheduleShutdown()
        launchNextIfNeeded()
    }

    /// Lepas gid terminal dari aria2 (hasil + opsi) agar tidak menumpuk.
    private func discardEngineResult(at index: Int) {
        guard items.indices.contains(index), let gid = items[index].engineId else { return }
        items[index].engineId = nil
        rpcFailCount.removeValue(forKey: gid)
        if URLSessionEngine.isEngineID(gid) {
            Task { try? await URLSessionEngine.shared.cancel(engineId: gid) }
        } else {
            Task { await self.aria2.discard(engineId: gid) }
        }
    }

    /// Shutdown tertunda (dijadwalkan saat semua selesai, batal bila ada unduhan baru).
    private var shutdownTask: Task<Void, Never>?

    /// Syarat shutdown: ada item dan semuanya sudah selesai/gagal (tak ada yang
    /// berjalan, antre, atau dijeda — jeda berarti pengguna ingin lanjut nanti).
    nonisolated static func shouldShutdown(items: [DownloadItem]) -> Bool {
        guard !items.isEmpty else { return false }
        return items.allSatisfy { $0.status == .completed || $0.status == .failed }
    }

    /// Jadwalkan matikan komputer 60 detik lagi bila syarat terpenuhi.
    /// Idempoten: hanya satu jadwal aktif. Batal otomatis via cancelPendingShutdown().
    func maybeScheduleShutdown() {
        guard settings.shutdownWhenDone || settings.sleepWhenDone, shutdownTask == nil else { return }
        guard QueueManager.shouldShutdown(items: items) else { return }
        let sleeping = !settings.shutdownWhenDone && settings.sleepWhenDone
        Logger.log(sleeping ? "tidur terjadwal 60 dtk" : "shutdown terjadwal 60 dtk")
        NotificationService.shared.notifyShutdownCountdown(sleeping: sleeping)
        shutdownTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled else { return }
            mainRun { self.executeShutdown() }
        }
    }

    func cancelPendingShutdown() {
        if shutdownTask != nil {
            Logger.log("shutdown dibatalkan (ada aktivitas baru)")
        }
        shutdownTask?.cancel()
        shutdownTask = nil
    }

    private func executeShutdown() {
        shutdownTask = nil
        guard settings.shutdownWhenDone || settings.sleepWhenDone,
              QueueManager.shouldShutdown(items: items) else { return }
        let command = settings.shutdownWhenDone ? "shut down" : "sleep"
        Logger.log("aksi daya dieksekusi: \(command)")
        // `osascript` bisa menggantung (dialog izin Aksesibilitas). Menunggunya
        // di MainActor membekukan seluruh UI, jadi jalankan di luar main.
        Task.detached(priority: .userInitiated) {
            var failed = false
            do {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                proc.arguments = ["-e", "tell application \"System Events\" to \(command)"]
                try proc.run()
                proc.waitUntilExit()
                failed = proc.terminationStatus != 0
            } catch {
                Logger.log("shutdown gagal: \(error)")
                failed = true
            }
            if failed {
                await MainActor.run { NotificationService.shared.notifyShutdownFailed() }
            }
        }
    }
    /// Verifikasi tantangan Cloudflare ("Just a moment...") untuk link HTTP
    /// yang gagal 403. Hanya dibaca maks 8KB lalu berhenti (aman memori).
    private func probeCloudflare(item: DownloadItem) async -> Bool {
        guard let url = URL(string: item.urlString) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("bytes=0-8191", forHTTPHeaderField: "Range")
        for (k, v) in effectiveHeaders(for: item) { req.setValue(v, forHTTPHeaderField: k) }
        req.timeoutInterval = 15
        guard let result = await Self.fetchSnippet(req, limit: 8192),
              result.statusCode == 403 || result.statusCode == 503 else { return false }
        return isCloudflareChallenge(statusCode: result.statusCode, bodySnippet: result.snippet)
    }

    /// Hasil verifikasi checksum. Membedakan "tidak cocok" (file boleh
    /// dihapus) dari "tidak bisa dibaca" (file TIDAK boleh dihapus).
    enum ChecksumOutcome {
        case ok
        case mismatch(String)
        case unreadable(String)
    }

    nonisolated static func verifyChecksum(path: String, expectedRaw: String?) -> ChecksumOutcome {
        guard let expected = ExpectedChecksum.parse(expectedRaw) else { return .ok }
        guard let actual = try? fileChecksumThrowing(path: path,
                                                     algorithm: expected.algorithm) else {
            Logger.log("checksum tidak terverifikasi (gagal baca): \(path)")
            return .unreadable(NSLocalizedString("err.checksumUnreadable",
                value: "Checksum belum terverifikasi karena file gagal dibaca.",
                comment: ""))
        }
        guard actual.lowercased() != expected.hex.lowercased() else { return .ok }
        let message = String(format: NSLocalizedString("err.checksum",
            value: "Checksum tidak cocok. Diharapkan %@, didapat %@.", comment: ""),
            expected.hex, actual)
        return .mismatch(message)
    }

    /// Hash file di luar MainActor. `verifyChecksum` membaca seluruh file
    /// secara streaming; menjalankannya di main thread membekukan UI.
    nonisolated static func verifyChecksumOffMain(path: String,
                                                 expectedRaw: String?) async -> ChecksumOutcome {
        await Task.detached(priority: .utility) {
            QueueManager.verifyChecksum(path: path, expectedRaw: expectedRaw)
        }.value
    }

    /// Verifikasi checksum file hasil unduhan. Kembalikan pesan bila tidak cocok.
    /// (Wrapper kompatibel: hasil `.unreadable` sengaja bukan mismatch.)
    nonisolated static func checksumMismatch(path: String, expectedRaw: String?) -> String? {
        if case .mismatch(let message) = verifyChecksum(path: path, expectedRaw: expectedRaw) {
            return message
        }
        return nil
    }

    /// Validasi pasca-unduh: tolak halaman HTML yang menyamar jadi file
    /// (halaman login/konfirmasi/Cloudflare yang lolos — bukan file asli).
    /// Murni-sebagian (bisa diuji via file fixture): true = file sampah.
    nonisolated static func isHTMLInterstitial(path: String, fileName: String) -> Bool {
        guard let fh = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? fh.close() }
        let data = fh.readData(ofLength: 2048)
        guard !data.isEmpty else { return false }
        let head = String(data: data, encoding: .utf8)?.lowercased() ?? ""
        let isHTML = head.contains("<!doctype html") || head.contains("<html")
        guard isHTML else { return false }
        // HTML wajar hanya bila memang mengunduh dokumen web.
        let ext = (fileName as NSString).pathExtension.lowercased()
        return !["html", "htm", "xhtml", "shtml", "txt", "xml", "json"].contains(ext)
    }

    /// Halaman verifikasi Cloudflare (JS challenge) yang tersimpan sebagai
    /// "file" hasil unduhan. Penyebab paling umum "access denied" walau cookie
    /// benar: `cf_clearance` basi atau User-Agent tidak sama dengan browser
    /// yang menerbitkannya.
    nonisolated static func savedFileIsCloudflareChallenge(path: String) -> Bool {
        guard let fh = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? fh.close() }
        let data = fh.readData(ofLength: 8192)
        guard !data.isEmpty else { return false }
        let head = String(data: data, encoding: .utf8)?.lowercased() ?? ""
        let markers = ["__cf_chl", "cf-browser-verification", "just a moment",
                       "challenges.cloudflare.com", "cf-chl-", "cloudflare ray id"]
        return markers.contains { head.contains($0) }
    }

    private func recordSpeedSample(_ active: [DownloadItem]) {
        guard !active.isEmpty else {
            if !speedHistory.isEmpty { speedHistory.removeAll() }
            return
        }
        let total = active.reduce(Int64(0)) { $0 + $1.speedBytesPerSec }
        speedHistory.append(Double(total))
        if speedHistory.count > 60 { speedHistory.removeFirst(speedHistory.count - 60) }
    }

    private lazy var dockProgress = DockProgressView(frame: NSRect(origin: .zero, size: NSApp.dockTile.size))

    private func updateDockBadge() {
        updateDockBadge(active: items.filter { $0.status == .downloading })
    }

    private func updateDockBadge(active: [DownloadItem]) {
        let tile = NSApp.dockTile
        let badge = active.isEmpty ? nil : "\(active.count)"
        if tile.badgeLabel != badge { tile.badgeLabel = badge }
        guard !active.isEmpty else {
            if tile.contentView != nil {
                tile.contentView = nil
                tile.display()
            }
            return
        }
        // Rata-rata berbobot ukuran: unduhan besar tidak "kalah" oleh banyak
        // unduhan kecil yang hampir selesai.
        var weighted = 0.0
        var total = 0.0
        for it in active {
            let expected = Double(it.totalBytes)
            guard expected > 0 else { continue }
            let fraction = min(1.0, max(0.0, Double(it.downloadedBytes) / expected))
            weighted += fraction * expected
            total += expected
        }
        let fraction = total > 0 ? weighted / total : 0
        let needsAttach = tile.contentView !== dockProgress
        guard needsAttach || abs(fraction - dockProgress.fraction) > 0.005 else { return }
        dockProgress.fraction = fraction
        if needsAttach { tile.contentView = dockProgress }
        tile.display()
    }

    /// Settings bisa berubah tiap ketikan di panel Pengaturan — tulis sekali
    /// setelah periode tenang, bukan tiap perubahan.
    private func scheduleSettingsSave() {
        settingsSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Task { @MainActor in self.store.saveSettings(self.settings) }
        }
        settingsSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// Tanda tangan field struktural (tanpa progres byte/kecepatan). Progres
    /// yang hanya berubah sedikit tidak perlu encode + tulis seluruh antrean
    /// tiap 2 detik; cukup disimpan berkala.
    private var lastPersistedSignature: Int = 0
    private var lastSaveAt = Date.distantPast
    private var lastWidgetSnapshotAt = Date.distantPast

    /// Ringkasan untuk Widget (App Group). Dibatasi agar reload timeline
    /// tidak dipanggil tiap tick polling.
    private func publishWidgetSnapshot(force: Bool = false) {
        let now = Date()
        if !force, now.timeIntervalSince(lastWidgetSnapshotAt) < 5 { return }
        lastWidgetSnapshotAt = now
        let active = items.filter { $0.status == .downloading }
        SharedInbox.writeSnapshot(.init(
            active: active.count,
            queued: items.filter { $0.status == .queued }.count,
            completed: history.count,
            speed: active.reduce(Int64(0)) { $0 + $1.speedBytesPerSec },
            updatedAt: now))
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func persistedSignature() -> Int {
        var h = Hasher()
        for item in items {
            h.combine(item.id)
            h.combine(item.status)
            h.combine(item.fileName)
            h.combine(item.destinationPath)
            h.combine(item.totalBytes)
            h.combine(item.engineId)
            h.combine(item.priority)
            h.combine(item.startAt)
            h.combine(item.speedLimitKBps)
            h.combine(item.expectedChecksum)
            h.combine(item.errorMessage)
            h.combine(item.phaseDescription)
            h.combine(item.completedAt)
            h.combine(item.selectedTorrentFileIndexes)
            h.combine(item.headers)
        }
        return h.finalize()
    }

    /// Tulis state ke disk dengan koalesensi 2 detik. Perubahan struktural
    /// ditulis segera; progres saja ditulis paling sering tiap 15 detik.
    private func save() {
        let structural = persistedSignature() != lastPersistedSignature
        if !structural, Date().timeIntervalSince(lastSaveAt) < 15 { return }
        // JANGAN batalkan tulisan yang sudah menunggu. Dulu tiap poll (0,5 dtk)
        // menjadwal ulang, sehingga selama ada unduhan aktif item simpan tidak
        // pernah sempat jalan (starvation) dan state bisa hilang saat crash.
        // Work item membaca state TERBARU saat dieksekusi, jadi menahannya aman.
        guard saveWorkItem == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.saveWorkItem = nil
                self.lastPersistedSignature = self.persistedSignature()
                self.lastSaveAt = Date()
                self.store.saveQueue(self.items)
                self.publishWidgetSnapshot()
            }
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    /// Tulis segera (dipakai saat aplikasi keluar / operasi destruktif).
    private func saveNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        lastPersistedSignature = persistedSignature()
        lastSaveAt = Date()
        self.store.saveQueue(items)
        publishWidgetSnapshot(force: true)
    }

    /// Pindahkan salinan item selesai ke arsip riwayat (maks 500 entri).
    private func archiveToHistory(_ item: DownloadItem) {
        // Mode privat: jangan tinggalkan jejak riwayat.
        guard !settings.incognitoMode else { return }
        guard !history.contains(where: { $0.id == item.id }) else { return }
        // Sanitasi juga di memori: history.json sudah bersih, tetapi salinan
        // in-memory tidak boleh menyimpan cookie sampai aplikasi ditutup.
        history.insert(Self.sanitizeHistoryItem(item), at: 0)
        if history.count > 500 { history.removeLast(history.count - 500) }
        self.store.saveHistory(history)
    }

    func clearHistory() {
        history.removeAll()
        self.store.saveHistory([])
    }

    /// Hapus entri riwayat (opsional ikut hapus file dari disk).
    func removeFromHistory(_ targets: [DownloadItem], deleteFiles: Bool = false) {
        let ids = Set(targets.map { $0.id })
        let paths = deleteFiles
            ? history.filter { ids.contains($0.id) }.map(\.destinationPath)
            : []
        history.removeAll { ids.contains($0.id) }
        self.store.saveHistory(history)
        // Memindahkan file besar ke Sampah bisa memblokir main thread.
        guard !paths.isEmpty else { return }
        Task.detached(priority: .utility) {
            for path in paths { QueueManager.deleteFromDisk(path) }
        }
    }

    /// Kembalikan salinan item yang baru saja dihapus (Undo). Menyimpan status,
    /// progres, prioritas, jadwal, dan header persis seperti semula.
    /// Undo hanya untuk "Hapus dari Daftar Saja" — berkas yang sudah pindah ke
    /// Sampah sengaja tidak dikembalikan otomatis.
    func restoreDeleted(_ restored: [DownloadItem], toHistory: Bool = false) {
        guard !restored.isEmpty else { return }
        var existingItems = Set(items.map { $0.id })
        var existingHistory = Set(history.map { $0.id })
        // Iterasi terbalik karena setiap item disisipkan di indeks 0: urutan
        // akhir harus sama dengan snapshot aslinya.
        for original in restored.reversed() {
            var item = original
            if toHistory {
                guard !existingHistory.contains(item.id) else { continue }
                // Riwayat tidak boleh menyimpan cookie/authorization.
                item = Self.sanitizeHistoryItem(item)
                existingHistory.insert(item.id)
                history.insert(item, at: 0)
            } else {
                guard !existingItems.contains(item.id) else { continue }
                // Item yang dihapus saat masih aktif tidak punya task/engine
                // lagi. Tanpa normalisasi, status `.downloading` + engineId
                // basi membuat item menempati slot antrean selamanya.
                if item.status == .downloading || item.status == .seeding {
                    item.status = .queued
                }
                item.engineId = nil
                item.speedBytesPerSec = 0
                item.etaSeconds = 0
                existingItems.insert(item.id)
                items.insert(item, at: 0)
            }
            if !item.headers.isEmpty { KeychainStore.setItemHeaders(item.headers, for: item.id) }
        }
        if toHistory {
            store.saveHistory(history)
        } else {
            save()
            launchNextIfNeeded()
        }
    }
}
