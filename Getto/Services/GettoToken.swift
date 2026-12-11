import Foundation
import Security
import Darwin

/// Token rahasia per-install untuk server HTTP lokal (127.0.0.1:17842).
///
/// File berizin 0600 di Application Support. Ekstensi mendapat token lewat
/// jawaban `hello` native messaging, lalu mengirimnya sebagai header
/// `X-Getto-Token`. Aplikasi dan native host adalah DUA proses terpisah, jadi
/// pembuatan token harus dilindungi `flock` pada inode yang sama (bukan hanya
/// NSLock per-proses) agar tidak ada dua token yang saling menimpa.
enum GettoToken {
    static let tokenURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Getto/http-token")
    }()

    /// State global dibungkus objek Sendable; setiap field dilindungi lock
    /// masing-masing (static var mutable langsung tidak concurrency-safe).
    private final class TokenState: @unchecked Sendable {
        let lock = NSLock()
        let issuedAtLock = NSLock()
        var issuedAt: Date?
        let cacheLock = NSLock()
        var cachedToken: String?
        var cachedMTime: Date?
    }
    private static let state = TokenState()

    /// Kapan token yang sedang dipakai dibuat (di proses ini). Bila token
    /// dibuat proses lain, metadata file dipakai sebagai perkiraan.
    static var issuedAt: Date? {
        state.issuedAtLock.lock(); defer { state.issuedAtLock.unlock() }
        if let known = state.issuedAt { return known }
        guard let raw = try? String(contentsOf: tokenURL, encoding: .utf8),
              isValid(raw) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: tokenURL.path)
        return attrs?[.modificationDate] as? Date
    }

    /// Umur token saat ini; dipakai caller untuk rotasi otomatis di masa depan.
    static var age: TimeInterval? {
        guard let issuedAt = issuedAt else { return nil }
        return max(0, Date().timeIntervalSince(issuedAt))
    }

    /// Token saat ini. Buat sekali bila belum ada.
    static var current: String {
        if let existing = read() { return existing }
        state.lock.lock()
        defer { state.lock.unlock() }
        return withLockedFile { fd in
            // Baca ulang SETELAH mengambil file lock: proses lain mungkin baru
            // saja membuat token mientras kita menunggu.
            if let existing = readLocked(fd) { return existing }
            let token = makeToken()
            write(token, to: fd)
            return token
        }
    }

    /// Ganti token (dipakai endpoint /rotate-token). Token lama langsung invalid.
    /// Mengembalikan token baru.
    @discardableResult
    static func rotate() -> String {
        state.lock.lock()
        defer { state.lock.unlock() }
        return withLockedFile { fd in
            let token = makeToken()
            write(token, to: fd)
            return token
        }
    }

    /// Rotasi hanya bila token sudah lebih tua dari `maxAge`.
    /// Kembali `nil` bila belum perlu diganti.
    @discardableResult
    static func rotateIfOlderThan(_ maxAge: TimeInterval) -> String? {
        guard let age = age, age >= maxAge else { return nil }
        return rotate()
    }

    /// Baca tanpa generate. Mengembalikan nil bila file absen/rusak.
    /// Pembaikan izin dan `flock` bersama dipakai agar pembacaan tidak
    /// bertabrakan dengan `rotate()` yang memakai `flock` eksklusif.
    static func read() -> String? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: tokenURL.path)
        let mtime = attrs?[.modificationDate] as? Date
        state.cacheLock.lock()
        if let token = state.cachedToken, let mtime, state.cachedMTime == mtime {
            state.cacheLock.unlock()
            return token
        }
        state.cacheLock.unlock()
        let token = withLockedFile(exclusive: false) { fd in readLocked(fd) }
        if let token {
            state.cacheLock.lock()
            state.cachedToken = token
            state.cachedMTime = mtime
            state.cacheLock.unlock()
        }
        return token
    }

    private static func invalidateCache() {
        state.cacheLock.lock()
        state.cachedToken = nil
        state.cachedMTime = nil
        state.cacheLock.unlock()
    }

    // MARK: - File lock lintas-proses

    private static func withLockedFile<T>(exclusive: Bool = true, _ body: (Int32) -> T) -> T {
        let parent = tokenURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let flags: Int32 = exclusive ? (O_RDWR | O_CREAT) : O_RDWR
        let fd = tokenURL.path.withCString { open($0, flags, mode_t(0o600)) }
        guard fd >= 0 else { return body(-1) }
        // open() tidak mengubah izin file yang SUDAH ada. Perbaiki di sini,
        // baik jalur baca maupun jalur tulis.
        fchmod(fd, mode_t(0o600))
        let locked = flock(fd, exclusive ? LOCK_EX : LOCK_SH) == 0
        defer {
            if locked { flock(fd, LOCK_UN) }
            close(fd)
        }
        // Tanpa lock, jangan baca/tulis: caller akan memakai jalur fallback
        // (baca -> nil, tulis -> atomic rename) bila fd negatif dikirim.
        guard locked else { return body(-1) }
        return body(fd)
    }

    /// Baca dari fd yang SUDAH dikunci. Jangan dipanggil tanpa lock.
    private static func readLocked(_ fd: Int32) -> String? {
        guard fd >= 0 else { return nil }
        lseek(fd, 0, SEEK_SET)
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 256)
        let chunkSize = chunk.count
        while data.count <= 4096 {
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, chunkSize) }
            if n <= 0 { break }
            data.append(contentsOf: chunk[..<n])
        }
        guard let raw = String(data: data, encoding: .utf8), isValid(raw) else { return nil }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isValid(_ raw: String) -> Bool {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.count == 64 && token.allSatisfy { $0.isHexDigit }
    }

    /// Tulis ke file descriptor yang SUDAH dikunci. Menimpa in-place (tanpa
    /// atomic rename) supaya lock tetap melekat pada inode yang sama.
    private static func write(_ token: String, to fd: Int32) {
        guard fd >= 0 else {
            writeAtomically(token)
            return
        }
        let bytes = Array(token.utf8)
        lseek(fd, 0, SEEK_SET)
        ftruncate(fd, 0)
        bytes.withUnsafeBytes { raw in
            var sent = 0
            while sent < bytes.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: sent), bytes.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
        fchmod(fd, mode_t(0o600))
        invalidateCache()
        recordIssuedAt()
    }

    /// Fallback tanpa fd yang terkunci: tulis file sementara yang sudah 0600
    /// sejak `open` (tidak bergantung umask), lalu rename/atomic replace.
    private static func writeAtomically(_ token: String) {
        let dir = tokenURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tempURL = dir.appendingPathComponent("http-token.\(UUID().uuidString).tmp")
        let fd = tempURL.path.withCString {
            open($0, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
        }
        guard fd >= 0 else { return }
        defer { close(fd) }
        fchmod(fd, mode_t(0o600))
        let bytes = Array(token.utf8)
        bytes.withUnsafeBytes { raw in
            var sent = 0
            while sent < bytes.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: sent), bytes.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
        fsync(fd)

        let fm = FileManager.default
        if fm.fileExists(atPath: tokenURL.path) {
            if (try? fm.replaceItemAt(tokenURL, withItemAt: tempURL,
                                       backupItemName: nil, options: [])) == nil {
                try? fm.removeItem(at: tokenURL)
                try? fm.moveItem(at: tempURL, to: tokenURL)
            }
        } else {
            try? fm.moveItem(at: tempURL, to: tokenURL)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
        try? fm.removeItem(at: tempURL)
        invalidateCache()
        recordIssuedAt()
    }

    private static func recordIssuedAt() {
        state.issuedAtLock.lock()
        state.issuedAt = Date()
        state.issuedAtLock.unlock()
    }

    private static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else {
            // Fallback sangat jarang: dua UUID = 64 hex digit.
            return (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
