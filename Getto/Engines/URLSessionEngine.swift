import Foundation

/// Engine unduhan HTTP(S) berbasis URLSession.
///
/// - **HTTP/2** dinegosiasikan otomatis oleh URLSession untuk HTTPS.
/// - **HTTP/3** diaktifkan lewat `URLRequest.assumesHTTP3Capable` (macOS 11.3+);
///   URLSession melakukan QUIC racing tanpa menunggu Alt-Svc.
/// - Pause/resume memakai resume data dari URLSession.
///
/// Keterbatasan yang disengaja: URLSession tidak menyediakan throttle per task,
/// jadi batas kecepatan/mode lambat tetap ditangani aria2. FTP/SFTP/torrent
/// tetap memakai aria2. Gid engine ini berprefix `urlsession:` agar QueueManager
/// bisa merutekan status/kontrol tanpa menambah field baru ke DownloadItem.
final class URLSessionEngine: NSObject, DownloadEngine, @unchecked Sendable {
    static let shared = URLSessionEngine()
    static let gidPrefix = "urlsession:"

    nonisolated static func isEngineID(_ id: String) -> Bool {
        id.hasPrefix(gidPrefix)
    }

    /// State per gid; semua akses di bawah `lock`.
    private struct Entry {
        var request: URLRequest
        var destination: URL
        var task: URLSessionDownloadTask?
        var taskIdentifier: Int?
        var resumeData: Data?
        var paused = false
        var totalBytes: Int64 = 0
        var downloadedBytes: Int64 = 0
        var speed: Int64 = 0
        var lastSampleAt = Date()
        var lastSampleBytes: Int64 = 0
        var completed = false
        var error: String?
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var idByTask: [Int: String] = [:]
    private var session: URLSession!

    private override init() {
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 7 * 24 * 60 * 60
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    // MARK: - DownloadEngine

    func add(urlString: String, fileName: String, destinationDirectory: String, segments: Int,
             headers: [String: String] = [:], checksum: ExpectedChecksum? = nil,
             minSplitSize: Int64 = 1024 * 1024, mirrors: [String] = []) async throws -> String {
        let safeURL = try validatedHTTPURLString(urlString)
        guard let url = URL(string: safeURL) else { throw EngineError.invalidURL }
        let name = DownloadItem.sanitizedFileName(fileName)
        let directory = URL(fileURLWithPath: destinationDirectory, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.httpShouldHandleCookies = false
        // HTTP/3: biarkan URLSession melakukan QUIC racing. HTTP/2 tetap
        // dinegosiasikan otomatis bila server tidak mendukung HTTP/3.
        request.assumesHTTP3Capable = true
        for (key, value) in headers {
            guard let k = sanitizedHeaderKey(key) else { continue }
            request.setValue(sanitizedHeaderValue(value), forHTTPHeaderField: k)
        }

        let gid = Self.gidPrefix + UUID().uuidString
        let task = session.downloadTask(with: request)
        lock.withLock {
            entries[gid] = Entry(request: request,
                                 destination: directory.appendingPathComponent(name),
                                 task: task, taskIdentifier: task.taskIdentifier)
            idByTask[task.taskIdentifier] = gid
        }
        task.resume()
        return gid
    }

    func pause(engineId: String) async throws {
        let task: URLSessionDownloadTask? = lock.withLock {
            guard var entry = entries[engineId], let task = entry.task else { return nil }
            entry.paused = true
            entry.task = nil
            entries[engineId] = entry
            return task
        }
        guard let task else { return }
        cancelProducingResumeData(task, engineId: engineId)
    }

    /// Helper sinkron: `cancel(byProducingResumeData:)` tidak punya varian async.
    private func cancelProducingResumeData(_ task: URLSessionDownloadTask, engineId: String) {
        task.cancel(byProducingResumeData: { data in
            guard let data else { return }
            self.lock.withLock {
                if var current = self.entries[engineId] {
                    current.resumeData = data
                    self.entries[engineId] = current
                }
            }
        })
    }

    func resume(engineId: String) async throws {
        let session = self.session!
        let task: URLSessionDownloadTask? = lock.withLock {
            guard var entry = entries[engineId] else { return nil }
            let task: URLSessionDownloadTask
            if let data = entry.resumeData {
                task = session.downloadTask(withResumeData: data)
                entry.resumeData = nil
            } else {
                task = session.downloadTask(with: entry.request)
            }
            entry.task = task
            entry.paused = false
            entry.taskIdentifier = task.taskIdentifier
            entries[engineId] = entry
            idByTask[task.taskIdentifier] = engineId
            return task
        }
        task?.resume()
    }

    func cancel(engineId: String) async throws {
        let entry: Entry? = lock.withLock {
            let entry = entries.removeValue(forKey: engineId)
            if let id = entry?.taskIdentifier { idByTask.removeValue(forKey: id) }
            return entry
        }
        entry?.task?.cancel()
    }

    func status(engineId: String) async throws -> EngineStatus? {
        let snapshot: (total: Int64, done: Int64, speed: Int64, eta: Int64,
                       complete: Bool, error: String?, paths: [String])? = lock.withLock {
            guard let entry = entries[engineId] else { return nil }
            let speed = max(0, entry.speed)
            let remaining = max(0, entry.totalBytes - entry.downloadedBytes)
            return (entry.totalBytes, entry.downloadedBytes, speed,
                    speed > 0 ? remaining / speed : 0, entry.completed, entry.error,
                    entry.completed ? [entry.destination.path] : [])
        }
        guard let snapshot else { return nil }
        return EngineStatus(
            totalBytes: snapshot.total,
            downloadedBytes: snapshot.done,
            speedBytesPerSec: snapshot.speed,
            etaSeconds: snapshot.eta,
            numSeeds: 0,
            numPeers: 0,
            uploadSpeed: 0,
            isComplete: snapshot.complete,
            errorMessage: snapshot.error,
            followsGid: nil,
            filePaths: snapshot.paths,
            isMultiFileTorrent: false,
            isSeeder: false,
            uploadLength: 0,
            downloadLength: snapshot.done
        )
    }

    /// Hentikan semua task (dipakai saat aplikasi keluar).
    func cancelAll() {
        let tasks: [URLSessionDownloadTask] = lock.withLock {
            let tasks = entries.values.compactMap { $0.task }
            entries.removeAll()
            idByTask.removeAll()
            return tasks
        }
        tasks.forEach { $0.cancel() }
    }
}

// MARK: - URLSessionDownloadDelegate

extension URLSessionEngine: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        lock.withLock {
            guard let id = idByTask[downloadTask.taskIdentifier],
                  var entry = entries[id] else { return }
            entry.downloadedBytes = totalBytesWritten
            if totalBytesExpectedToWrite > 0 { entry.totalBytes = totalBytesExpectedToWrite }
            let now = Date()
            let elapsed = now.timeIntervalSince(entry.lastSampleAt)
            if elapsed >= 0.5 {
                entry.speed = Int64(max(0, Double(totalBytesWritten - entry.lastSampleBytes) / elapsed))
                entry.lastSampleAt = now
                entry.lastSampleBytes = totalBytesWritten
            }
            entries[id] = entry
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let destination: URL? = lock.withLock {
            guard let id = idByTask[downloadTask.taskIdentifier] else { return nil }
            return entries[id]?.destination
        }
        guard let destination else { return }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
        } catch {
            lock.withLock {
                guard let id = idByTask[downloadTask.taskIdentifier],
                      var current = entries[id] else { return }
                current.error = error.localizedDescription
                entries[id] = current
            }
            return
        }

        let size = ((try? fm.attributesOfItem(atPath: destination.path))?[.size] as? NSNumber)?.int64Value ?? 0
        lock.withLock {
            guard let id = idByTask[downloadTask.taskIdentifier],
                  var current = entries[id] else { return }
            current.completed = true
            current.totalBytes = max(current.totalBytes, size)
            current.downloadedBytes = current.totalBytes
            current.speed = 0
            entries[id] = current
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock {
            guard let id = idByTask[task.taskIdentifier], var entry = entries[id] else { return }
            if let error {
                if entry.paused {
                    entry.resumeData = (error as? URLError)?.downloadTaskResumeData ?? entry.resumeData
                } else if (error as NSError).code != NSURLErrorCancelled {
                    entry.error = error.localizedDescription
                }
            }
            entries[id] = entry
        }
    }
}
