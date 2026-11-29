import XCTest
import Foundation
@testable import Getto

/// Regresi keamanan & kanonicalisasi yang sebelumnya tidak ter-cover.
/// Semua pengujian murni — tidak memerlukan jaringan, aria2, atau UI.
final class GettoSecurityTests: XCTestCase {

    // MARK: - Redaksi log

    func testRedactStripsEveryCookiePair() {
        let input = "Cookie: a=1; b=2; c=3"
        let out = Logger.redact(input)
        XCTAssertFalse(out.contains("a=1"), out)
        XCTAssertFalse(out.contains("b=2"), out)
        XCTAssertFalse(out.contains("c=3"), out)
    }

    func testRedactStripsURLUserInfo() {
        let out = Logger.redact("fetch https://user:pass@example.com/file?token=abc&x=1 done")
        XCTAssertFalse(out.contains("user:pass"), out)
        XCTAssertFalse(out.contains("token=abc"), out)
        XCTAssertTrue(out.contains("example.com/file"), out)
    }

    func testRedactStripsSecretsAndKeepsPlainText() {
        let out = Logger.redact("Authorization: Bearer secret123 and X-Getto-Token: abcdef")
        XCTAssertFalse(out.contains("secret123"), out)
        XCTAssertFalse(out.contains("abcdef"), out)
        XCTAssertTrue(out.contains("Authorization"), out)
        XCTAssertTrue(Logger.redact("download selesai") == "download selesai")
    }

    // MARK: - Header

    private func value(_ headers: [String: String], for key: String) -> String? {
        headers.first(where: { $0.key.lowercased() == key.lowercased() })?.value
    }

    func testSanitizedHeadersCanonicalizesKeys() {
        let out = QueueManager.sanitizedHeaders([
            "COOKIE": "session=abc",
            "x-CUSTOM": "ok",
            "REFERER": "https://a.test"
        ])
        XCTAssertEqual(value(out, for: "cookie"), "session=abc")
        XCTAssertEqual(value(out, for: "x-custom"), "ok")
        XCTAssertEqual(value(out, for: "referer"), "https://a.test")
        XCTAssertEqual(out.count, 3)
    }

    func testSanitizedHeaderValueStripsAllControlScalars() {
        XCTAssertEqual(sanitizedHeaderValue("ab\tcd\u{01}ef\u{7F}gh"), "abcdefgh")
    }

    // MARK: - Checksum

    func testExpectedChecksumRejectsShortPrefixedHex() {
        XCTAssertNil(ExpectedChecksum.parse("md5:abc"))
        XCTAssertNil(ExpectedChecksum.parse("sha256:abc"))
        XCTAssertNotNil(ExpectedChecksum.parse(
            "sha256:" + String(repeating: "a", count: 64)))
        XCTAssertNotNil(ExpectedChecksum.parse(
            "md5:" + String(repeating: "a", count: 32)))
    }

    // MARK: - Nama file & URL

    func testSanitizedFileNameStripsControlCharacters() {
        let name = DownloadItem.sanitizedFileName("laporan\r\nEvil: 1.pdf")
        XCTAssertFalse(name.contains("\r"), name)
        XCTAssertFalse(name.contains("\n"), name)
        XCTAssertFalse(name.contains(":"), name)
    }

    func testIncomingURLAcceptsFTPLikeClipboard() {
        XCTAssertTrue(URLRouter.isAllowedIncomingURL("ftp://example.com/file.zip"))
        XCTAssertFalse(URLRouter.isAllowedIncomingURL("file:///etc/passwd"))
        XCTAssertFalse(URLRouter.isAllowedIncomingURL("javascript:alert(1)"))
    }

    func testClipboardTrimsTrailingParentheses() {
        let urls = ClipboardService.extractURLs(from: "(https://a.test/f.mp4)")
        XCTAssertEqual(urls, ["https://a.test/f.mp4"])
    }

    // MARK: - Perilaku antrean kritis

    func testRequeueSemanticsAreDocumentedPurely() {
        // Pastikan helper murni klasifikasi error tidak berubah saat hardening.
        XCTAssertTrue(QueueManager.isRetryableError("connection timed out"))
        XCTAssertFalse(QueueManager.isRetryableError("403 forbidden"))
    }
}
