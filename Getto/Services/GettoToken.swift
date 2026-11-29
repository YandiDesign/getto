import Foundation
import Security

/// Token rahasia per-install untuk server HTTP lokal (127.0.0.1:17842).
///
/// Disimpan sebagai file biasa dengan izin 0600 (bukan UserDefaults yang
/// plaintext). Token dibuat sekali saat pertama dipakai, lalu dipakai ulang
/// antar launch. Ekstensi mendapat token lewat jawaban `hello` native
/// messaging, lalu mengirimnya sebagai header `X-Getto-Token`.
enum GettoToken {
    static let tokenURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Getto/http-token")
    }()

    private static let lock = NSLock()

    /// Token saat ini. Generate + simpan bila belum ada.
    static var current: String {
        if let existing = read() { return existing }
        lock.lock()
        defer { lock.unlock() }
        // Cek lagi setelah lock: dua thread bisa masuk bersamaan.
        if let existing = read() { return existing }
        let token = makeToken()
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: tokenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try token.write(to: tokenURL, atomically: true, encoding: .utf8)
            // .atomic membuat file baru → izin harus di-set SETELAH write.
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
        } catch {
            Logger.log("token: gagal simpan ke file — pakai token sesi ini")
        }
        return token
    }

    /// Baca tanpa generate. Mengembalikan nil bila file absen/rusak.
    /// NativeHost memiliki pembacaan sendiri dengan jalur file yang identik
    /// (target GettoNativeHost hanya mengompilasi main.swift).
    static func read() -> String? {
        guard let raw = try? String(contentsOf: tokenURL, encoding: .utf8) else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count == 64, token.allSatisfy({ $0.isHexDigit }) else { return nil }
        return token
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
