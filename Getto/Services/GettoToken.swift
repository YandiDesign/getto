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
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Getto/http-token")
    }()

    private static let lock = NSLock()

    /// Token saat ini. Buat sekali bila belum ada.
    static var current: String {
        if let existing = read() { return existing }
        lock.lock()
        defer { lock.unlock() }
        return withLockedFile { fd in
            // Baca ulang SETELAH mengambil file lock: proses lain mungkin baru
            // saja membuat token mientras kita menunggu.
            if let existing = read() { return existing }
            let token = makeToken()
            write(token, to: fd)
            return token
        }
    }

    /// Ganti token (dipakai endpoint /rotate-token). Token lama langsung invalid.
    @discardableResult
    static func rotate() -> String {
        lock.lock()
        defer { lock.unlock() }
        return withLockedFile { fd in
            let token = makeToken()
            write(token, to: fd)
            return token
        }
    }

    /// Baca tanpa generate. Mengembalikan nil bila file absen/rusak.
    static func read() -> String? {
        guard let raw = try? String(contentsOf: tokenURL, encoding: .utf8) else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count == 64, token.allSatisfy({ $0.isHexDigit }) else { return nil }
        return token
    }

    // MARK: - File lock lintas-proses

    private static func withLockedFile<T>(_ body: (Int32) -> T) -> T {
        let parent = tokenURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let fd = tokenURL.path.withCString { open($0, O_RDWR | O_CREAT, mode_t(0o600)) }
        guard fd >= 0 else { return body(-1) }
        flock(fd, LOCK_EX)
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        return body(fd)
    }

    /// Tulis ke file descriptor yang SUDAH dikunci. Menimpa in-place (tanpa
    /// atomic rename) supaya lock tetap melekat pada inode yang sama.
    private static func write(_ token: String, to fd: Int32) {
        guard fd >= 0 else {
            try? token.write(to: tokenURL, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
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
