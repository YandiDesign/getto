import XCTest
@testable import Getto

/// Pengujian fungsi murni yang rawan regresi: parsing URL, sanitasi header,
/// nama file, dan kondisi shutdown. Tidak memerlukan jaringan atau aria2.
final class GettoCoreTests: XCTestCase {

    func testHeaderAllowlistRejectsDangerousKeys() {
        let input = [
            "User-Agent": "Mozilla/5.0",
            "Cookie": "session=abc",
            "Authorization": "Bearer secret",
            "Host": "evil.example",
            "Content-Length": "999",
            "X-Custom": "ok"
        ]
        let out = QueueManager.sanitizedHeaders(input)
        XCTAssertEqual(out["User-Agent"], "Mozilla/5.0")
        XCTAssertEqual(out["Cookie"], "session=abc")
        XCTAssertEqual(out["X-Custom"], "ok")
        XCTAssertNil(out["Authorization"])
        XCTAssertNil(out["Host"])
        XCTAssertNil(out["Content-Length"])
    }

    func testHeaderAllowlistStripsControlCharacters() {
        let out = QueueManager.sanitizedHeaders(["Referer": "https://a.test\r\nInjected: 1"])
        XCTAssertEqual(out["Referer"], "https://a.testInjected: 1")
    }

    func testVideoHostUsesExactDomainNotSubstring() {
        XCTAssertTrue(ClipboardService.isVideoURL("https://www.youtube.com/watch?v=abc"))
        XCTAssertTrue(ClipboardService.isVideoURL("https://m.youtube.com/watch?v=abc"))
        XCTAssertTrue(ClipboardService.isVideoURL("https://x.com/user/status/1"))
        XCTAssertFalse(ClipboardService.isVideoURL("https://fox.com/video.mp4"))
        XCTAssertFalse(ClipboardService.isVideoURL("https://example.com/?to=youtube.com"))
    }

    func testExtractURLsFromMixedWhitespace() {
        let text = "https://a.test/f.mp4\nhttps://b.test/g.zip  magnet:?xt=urn:btih:abc"
        let urls = ClipboardService.extractURLs(from: text)
        XCTAssertEqual(urls.count, 3)
        XCTAssertTrue(urls[2].hasPrefix("magnet:?"))
    }

    func testSanitizedFileNameIsByteSafe() {
        let long = String(repeating: "é", count: 200)
        let name = DownloadItem.sanitizedFileName(long)
        XCTAssertLessThanOrEqual(name.utf8.count, 240)
        XCTAssertFalse(name.contains(".."))
        XCTAssertFalse(name.contains("/"))
    }

    func testContentDispositionRFC5987() {
        let cd = "attachment; filename=\"fallback.txt\"; filename*=UTF-8''laporan%20bulanan.pdf"
        XCTAssertEqual(QueueManager.filenameFromContentDisposition(cd), "laporan bulanan.pdf")
    }

    func testShutdownRequiresAllFinishedAndNonEmpty() {
        XCTAssertFalse(QueueManager.shouldShutdown(items: []))
        var item = DownloadItem(urlString: "https://a.test/f", fileName: "f", destinationPath: "/tmp/f")
        item.status = .completed
        XCTAssertTrue(QueueManager.shouldShutdown(items: [item]))
        item.status = .paused
        XCTAssertFalse(QueueManager.shouldShutdown(items: [item]))
    }
}
