import Foundation
import Darwin

/// Jembatan kecil antar-target lewat App Group:
/// - `pending.json`: tautan dari Share Extension yang belum diambil aplikasi.
/// - `snapshot.json`: ringkasan antrean untuk Widget.
///
/// File yang sama dikompilasi ke target app, widget, dan share extension.
enum SharedInbox {
    static let appGroup = "group.com.getto.app"

    struct Entry: Codable, Sendable {
        var url: String
        var addedAt: Date
    }

    struct Snapshot: Codable, Sendable {
        var active: Int = 0
        var queued: Int = 0
        var completed: Int = 0
        var speed: Int64 = 0
        var updatedAt: Date = .distantPast

        static let empty = Snapshot()
    }

    private static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    private static var pendingURL: URL? {
        container?.appendingPathComponent("pending.json", isDirectory: false)
    }

    private static var snapshotURL: URL? {
        container?.appendingPathComponent("snapshot.json", isDirectory: false)
    }

    /// Kunci lintas-proses untuk pending.json: Share Extension dan aplikasi
    /// bisa menulis/menguras bersamaan (read-modify-write tanpa kunci = entri
    /// hilang). Lock file terpisah karena pending.json dihapus saat drain.
    private static func withPendingLock<T>(_ body: () -> T) -> T {
        guard let container else { return body() }
        let lockPath = container.appendingPathComponent("pending.lock").path
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return body() }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return body() }
        defer { flock(fd, LOCK_UN) }
        return body()
    }

    /// Tambahkan tautan dari Share Extension (dedupe, maks 50).
    static func enqueue(_ urls: [String]) {
        guard pendingURL != nil else { return }
        withPendingLock {
            guard let pendingURL else { return }
            var entries = readEntries()
            for url in urls where !url.isEmpty && !entries.contains(where: { $0.url == url }) {
                entries.append(Entry(url: url, addedAt: Date()))
            }
            if entries.count > 50 { entries.removeFirst(entries.count - 50) }
            guard let data = try? JSONEncoder().encode(entries) else { return }
            try? data.write(to: pendingURL, options: .atomic)
        }
    }

    /// Ambil dan kosongkan antrean tertunda. Dipanggil aplikasi saat aktif.
    static func drain() -> [String] {
        guard pendingURL != nil else { return [] }
        return withPendingLock {
            guard let pendingURL else { return [] }
            let entries = readEntries()
            try? FileManager.default.removeItem(at: pendingURL)
            return entries.map(\.url)
        }
    }

    private static func readEntries() -> [Entry] {
        guard let pendingURL,
              let data = try? Data(contentsOf: pendingURL),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            return []
        }
        return entries
    }

    static func writeSnapshot(_ snapshot: Snapshot) {
        guard let snapshotURL,
              let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: snapshotURL, options: .atomic)
    }

    static func readSnapshot() -> Snapshot? {
        guard let snapshotURL,
              let data = try? Data(contentsOf: snapshotURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else {
            return nil
        }
        return snapshot
    }
}
