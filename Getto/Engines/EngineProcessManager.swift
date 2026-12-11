import Foundation
import Darwin

/// Kotak pembawa nilai non-Sendable ke closure `@Sendable` ketika aksesnya
/// sudah diserialkan di tempat lain. Sengaja sempit: jangan menyimpan state
/// yang bisa diubah di dalamnya.
final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// Pastikan sebuah aksi (biasanya `cont.resume`) hanya terjadi satu kali,
/// walau dipicu dari termination handler, watchdog, dan jalur error sekaligus.
/// Akses `fired` dilindungi lock → aman dipakai lintas thread.
final class OnceGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    func fire(_ body: () -> Void) {
        lock.lock()
        guard !fired else { lock.unlock(); return }
        fired = true
        lock.unlock()
        body()
    }
}

/// Menjalankan & menghentikan binary pendukung (aria2c, yt-dlp, ffmpeg)
/// lewat Process dengan async/await + streaming output + cleanup saat keluar.
/// `Process` bukan Sendable; bungkus ini hanya dipakai watchdog `asyncAfter`.
private final class ProcessBox: @unchecked Sendable {
    let process: Process
    init(_ process: Process) { self.process = process }
}

/// Watchdog untuk proses yang bisa macet tanpa menghasilkan output (yt-dlp).
/// `onStall` dipanggil tepat sekali setelah proses di-terminate; pemanggil
/// memakainya untuk me-resume continuation dengan error yang jelas.
private final class OutputWatchdog: @unchecked Sendable {
    // Semua state dilindungi `lock`; `process` hanya dibaca.
    private let lock = NSLock()
    private let started = Date()
    private var lastOutput = Date()
    private var fired = false
    private let process: Process
    private let idleTimeout: TimeInterval?
    private let maxRuntime: TimeInterval?
    private let onStall: (String) -> Void
    private let interval: TimeInterval

    init(process: Process, idleTimeout: TimeInterval?, maxRuntime: TimeInterval?,
         onStall: @escaping (String) -> Void) {
        self.process = process
        self.idleTimeout = idleTimeout
        self.maxRuntime = maxRuntime
        self.onStall = onStall
        let smallest = [idleTimeout, maxRuntime].compactMap { $0 }.min() ?? 5
        self.interval = max(0.5, min(2.0, smallest / 2.0))
    }

    func noteOutput() {
        lock.lock(); lastOutput = Date(); lock.unlock()
    }

    func start() { schedule() }

    private func schedule() {
        // Retain kuat sampai proses selesai: blok ini dilepas setelah `check`
        // memutuskan tidak menjadwalkan ulang.
        DispatchQueue.global().asyncAfter(deadline: .now() + interval) { self.check() }
    }

    private func check() {
        guard process.isRunning else { return }
        let now = Date()
        lock.lock()
        let alreadyFired = fired
        let idleFor = now.timeIntervalSince(lastOutput)
        lock.unlock()
        guard !alreadyFired else { return }

        var reason: String?
        if let cap = maxRuntime, now.timeIntervalSince(started) >= cap {
            reason = NSLocalizedString("err.mediaTimeoutTotal",
                value: "timeout: unduhan media melebihi batas waktu. Coba lagi.", comment: "")
        } else if let idle = idleTimeout, idleFor >= idle {
            reason = String(format: NSLocalizedString("err.mediaTimeoutIdle",
                value: "timeout: unduhan media tidak memberi progres selama %d menit. Coba lagi.", comment: ""),
                Int(idle / 60))
        }
        if let reason {
            lock.lock()
            let shouldFire = !fired
            fired = true
            lock.unlock()
            guard shouldFire else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
                if self.process.isRunning { _ = kill(self.process.processIdentifier, SIGKILL) }
            }
            onStall(reason)
            return
        }
        schedule()
    }
}

// Daftar proses dilindungi `lock`; pemanggilan Process sendiri aman dari
// beberapa thread selama aksesnya diserialkan oleh pemilik proses.
final class EngineProcessManager: @unchecked Sendable {
    static let shared = EngineProcessManager()
    private var running: [Process] = []
    private let lock = NSLock()

    private init() {}

    /// Subdirektori helper sesuai slice yang sedang berjalan
    /// (ditentukan saat kompilasi per-arch, tepat walau dipaksa Rosetta).
    #if arch(arm64)
    private let helperArchDir = "arm64"
    #else
    private let helperArchDir = "x86_64"
    #endif

    /// Buffer byte per pipe. Pemisahan dilakukan pada byte 0x0A sehingga
    /// karakter UTF-8 multibyte yang terbelah antar `availableData` tidak
    /// pernah di-decode terpisah. Baris unfinished disimpan sampai newline
    /// berikutnya (atau di-flush saat proses berakhir).
    private final class LineBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var pending = Data()

        func append(_ chunk: Data, emit: (String) -> Void) {
            guard !chunk.isEmpty else { return }
            lock.lock()
            pending.append(chunk)
            var lines: [String] = []
            while let nl = pending.firstIndex(of: 0x0A) {
                var line = Data(pending[..<nl])
                pending = Data(pending[pending.index(after: nl)...])
                if line.last == 0x0D { line.removeLast() }
                if let s = String(data: line, encoding: .utf8), !s.isEmpty { lines.append(s) }
            }
            lock.unlock()
            for line in lines { emit(line) }
        }

        func finish(_ emit: (String) -> Void) {
            lock.lock()
            let rest = pending
            pending = Data()
            lock.unlock()
            if !rest.isEmpty, let s = String(data: rest, encoding: .utf8), !s.isEmpty { emit(s) }
        }
    }

    /// Path binary di dalam bundle: Contents/MacOS/bin/<arch>/<name> atau
    /// Resources/bin/<arch>/<name>.
    /// Fallback ke Resources/bin/<name> (kompatibilitas) lalu ke PATH sistem.
    func binaryPath(named name: String) -> URL? {
        let fm = FileManager.default
        let bundleBin = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/bin/\(helperArchDir)/\(name)")
        if fm.isExecutableFile(atPath: bundleBin.path) { return bundleBin }
        if let resDir = Bundle.main.resourceURL?.appendingPathComponent("bin/\(helperArchDir)", isDirectory: true) {
            let candidate = resDir.appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        if let res = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "bin") {
            if fm.isExecutableFile(atPath: res.path) { return res }
        }
        // Fallback PATH sistem (berguna saat dev tanpa bundle penuh).
        let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        let commonDirs = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/miniconda3/bin", "/usr/bin"]
        for dir in pathDirs + commonDirs {
            guard !dir.isEmpty else { continue }
            let p = (dir as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
        }
        return nil
    }

    private func register(_ p: Process) {
        lock.lock(); running.append(p); lock.unlock()
    }

    private func unregister(_ p: Process) {
        lock.lock()
        if let i = running.firstIndex(where: { $0 === p }) { running.remove(at: i) }
        lock.unlock()
    }

    /// Jalankan proses. Secara default perilaku tidak berubah: tidak ada
    /// watchdog. Pemanggil yang prosesnya bisa macet (media) bisa memberi
    /// `idleTimeout` / `maxRuntime`; saat watchdog melewati batas, proses
    /// di-terminate dan `onStall` dipanggil (pemanggil me-resume continuation).
    @discardableResult
    func launch(executable: URL, arguments: [String],
                idleTimeout: TimeInterval? = nil, maxRuntime: TimeInterval? = nil,
                onStall: ((String) -> Void)? = nil,
                onLine: ((String) -> Void)? = nil) throws -> Process {
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let lineBuffer = LineBuffer()
        let watchdog: OutputWatchdog? = {
            guard let onStall, idleTimeout != nil || maxRuntime != nil else { return nil }
            return OutputWatchdog(process: p, idleTimeout: idleTimeout,
                                  maxRuntime: maxRuntime, onStall: onStall)
        }()
        // Bungkus callback non-Sendable agar bisa ditangkap closure @Sendable
        // milik FileHandle tanpa data race (callback hanya dipanggil serial).
        let onLineBox = UncheckedBox(onLine)
        let emitLine: @Sendable (String) -> Void = { line in
            watchdog?.noteOutput()
            onLineBox.value?(line)
        }
        if onLine != nil {
            pipe.fileHandleForReading.readabilityHandler = { handle in
                // Hitung aktivitas pada SETIAP data yang masuk, bukan hanya
                // baris lengkap — saat yt-dlp menggabungkan/video-metadata
                // bisa lama tanpa newline, dan watchdog tidak boleh mengira
                // proses macet.
                watchdog?.noteOutput()
                lineBuffer.append(handle.availableData, emit: emitLine)
            }
        } else {
            // Tetap kuras pipe walau tidak ada listener, agar tidak deadlock.
            pipe.fileHandleForReading.readabilityHandler = { handle in
                _ = handle.availableData
                watchdog?.noteOutput()
            }
        }
        // Cleanup internal: handler ini sengaja dipasang di sini. Pemanggil
        // yang perlu handler sendiri harus memakai `addTerminationHandler`,
        // bukan menimpa properti `terminationHandler`.
        p.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            let tail = pipe.fileHandleForReading.readDataToEndOfFile()
            lineBuffer.append(tail) { line in emitLine(line) }
            lineBuffer.finish { line in emitLine(line) }
            self?.unregister(proc)
        }
        register(p)
        do {
            try p.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            unregister(p)
            throw error
        }
        watchdog?.start()
        return p
    }

    /// Tambah handler terminasi tanpa menghapus cleanup internal `launch`.
    func addTerminationHandler(to process: Process, _ handler: @escaping (Process) -> Void) {
        let previousBox = UncheckedBox(process.terminationHandler)
        let handlerBox = UncheckedBox(handler)
        process.terminationHandler = { proc in
            previousBox.value?(proc)
            handlerBox.value(proc)
        }
    }

    func terminateAll() {
        lock.lock(); let procs = running; running.removeAll(); lock.unlock()
        for p in procs where p.isRunning { p.terminate() }
    }

    /// Hentikan proses lalu tunggu sampai benar-benar keluar sebelum caller
    /// menyentuh file hasil (mencegah race terminate-vs-trash).
    @MainActor
    func waitUntilTerminated(_ processes: [Process], timeout: TimeInterval = 3) async {
        for p in processes {
            if p.isRunning { p.terminate() }
            guard p.isRunning else { continue }
            let box = ProcessBox(p)
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let once = OnceGuard()
                addTerminationHandler(to: p) { _ in once.fire { cont.resume() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if box.process.isRunning { _ = kill(box.process.processIdentifier, SIGKILL) }
                    once.fire { cont.resume() }
                }
            }
        }
    }

    /// Jalankan sekali & tunggu selesai, kembalikan output + exit code.
    func runOnce(executable: URL, arguments: [String], timeout: TimeInterval = 120) async throws -> (output: String, exitCode: Int32) {
        try await withCheckedThrowingContinuation { cont in
            let once = OnceGuard()
            do {
                let p = Process()
                p.executableURL = executable
                p.arguments = arguments
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                // Kuras pipe selama proses berjalan agar output besar (dump-json)
                // tidak deadlock memenuhi buffer pipe 64KB.
                final class OutputBox: @unchecked Sendable { var data = Data() }
                let box = OutputBox()
                let boxLock = NSLock()
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else { return }
                    boxLock.lock(); box.data.append(chunk); boxLock.unlock()
                }
                p.terminationHandler = { proc in
                    pipe.fileHandleForReading.readabilityHandler = nil
                    boxLock.lock()
                    box.data.append(pipe.fileHandleForReading.readDataToEndOfFile())
                    let out = String(data: box.data, encoding: .utf8) ?? ""
                    box.data.removeAll(keepingCapacity: false)
                    boxLock.unlock()
                    self.unregister(proc)
                    once.fire { cont.resume(returning: (out, proc.terminationStatus)) }
                }
                register(p)
                do {
                    try p.run()
                } catch {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    unregister(p)
                    throw error
                }
                let pbox = ProcessBox(p)
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    let proc = pbox.process
                    guard proc.isRunning else { return }
                    proc.terminate()
                    // Beri waktu keluar bersih, lalu paksa kill via C API
                    // (Process.kill() tidak tersedia di macOS SDK 13.3).
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
                        let proc = pbox.process
                        if proc.isRunning { _ = kill(proc.processIdentifier, SIGKILL) }
                    }
                }
            } catch {
                once.fire { cont.resume(throwing: error) }
            }
        }
    }
}
