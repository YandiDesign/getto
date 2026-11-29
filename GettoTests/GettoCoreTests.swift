import XCTest
import Foundation
@testable import Getto

/// Pengujian fungsi murni yang rawan regresi: parsing URL, sanitasi header,
/// nama file, checksum, penjadwalan, dan kondisi shutdown. Tidak memerlukan
/// jaringan maupun aria2.
final class GettoCoreTests: XCTestCase {

    // MARK: - Header & URL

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

    func testSanitizedHeadersAllowsClientHints() {
        let out = QueueManager.sanitizedHeaders([
            "Sec-CH-UA": "\"Chromium\";v=\"120\"",
            "Accept-Language": "id-ID,id;q=0.9",
            "X-Token-Like": "abc"
        ])
        XCTAssertEqual(out.count, 3)
        XCTAssertNotNil(out["Sec-CH-UA"])
    }

    func testIsValidHTTPHeaderKey() {
        XCTAssertTrue(isValidHTTPHeaderKey("X-Custom"))
        XCTAssertTrue(isValidHTTPHeaderKey("Sec-CH-UA"))
        XCTAssertFalse(isValidHTTPHeaderKey("Bad Key"))
        XCTAssertFalse(isValidHTTPHeaderKey("A:B"))
        XCTAssertFalse(isValidHTTPHeaderKey(""))
    }

    func testSafeHeaderLinesDropsInvalidKeysAndSanitizesValues() {
        let lines = safeHeaderLines([
            "Cookie": "a=1\r\nEvil: 2",
            "Bad Key": "x",
            "Referer": "https://a.test"
        ])
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines.contains { $0.hasPrefix("Cookie: a=1Evil: 2") })
        XCTAssertFalse(lines.contains { $0.hasPrefix("Bad Key") })
    }

    func testSanitizedHeaderValueRemovesControlCharacters() {
        XCTAssertEqual(sanitizedHeaderValue("ab\r\ncd\u{00}ef"), "abcdef")
    }

    func testValidatedHTTPURLRejectsControlCharactersAndNonHTTP() {
        XCTAssertNoThrow(try validatedHTTPURLString("https://example.com/file?a=1"))
        XCTAssertThrowsError(try validatedHTTPURLString("https://example.com/\r\nX"))
        XCTAssertThrowsError(try validatedHTTPURLString("ftp://example.com/f"))
        XCTAssertThrowsError(try validatedHTTPURLString("--exec=evil"))
    }

    // MARK: - Deteksi situs & normalisasi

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

    func testGoogleDriveFileURLNormalization() {
        let url = "https://drive.google.com/file/d/ABC123/view?usp=sharing"
        let normalized = googleDriveDirectURL(url)
        XCTAssertNotNil(normalized)
        XCTAssertTrue(normalized!.contains("export=download"))
        XCTAssertTrue(normalized!.contains("id=ABC123"))
        XCTAssertTrue(normalized!.contains("confirm=t"))
    }

    func testGoogleDriveUCAddsConfirmOnlyWhenMissing() {
        let raw = "https://drive.google.com/uc?export=download&id=X"
        XCTAssertTrue(googleDriveDirectURL(raw)!.contains("confirm=t"))
        let already = "https://drive.google.com/uc?export=download&id=X&confirm=t"
        XCTAssertNil(googleDriveDirectURL(already))
    }

    func testGoogleDriveNonDriveReturnsNil() {
        XCTAssertNil(googleDriveDirectURL("https://example.com/file/d/ABC/view"))
    }

    func testCloudflareChallengeDetection() {
        XCTAssertTrue(isCloudflareChallenge(statusCode: 403,
                                            bodySnippet: "<title>Just a moment...</title>"))
        XCTAssertFalse(isCloudflareChallenge(statusCode: 200, bodySnippet: "<html>OK</html>"))
        XCTAssertFalse(isCloudflareChallenge(statusCode: 404, bodySnippet: "Just a moment"))
    }

    func testLooksLikeAccessDenied() {
        XCTAssertTrue(looksLikeAccessDenied("HTTP 403 Forbidden"))
        XCTAssertTrue(looksLikeAccessDenied("Access denied"))
        XCTAssertFalse(looksLikeAccessDenied("download complete"))
    }

    func testFriendlyErrorMessageMapping() {
        XCTAssertTrue(friendlyErrorMessage("ERROR: Private video").contains("privat"))
        XCTAssertTrue(friendlyErrorMessage("No space left on device").contains("Disk"))
        XCTAssertEqual(friendlyErrorMessage("random"), "random")
    }

    // MARK: - Nama file & template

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

    func testContentDispositionFallbackFilename() {
        XCTAssertEqual(QueueManager.filenameFromContentDisposition("attachment; filename=\"file.txt\""), "file.txt")
        XCTAssertNil(QueueManager.filenameFromContentDisposition("inline"))
    }

    func testDownloadItemFileCategoryMapping() {
        func category(_ name: String) -> SidebarSelection {
            DownloadItem(urlString: "https://a.test/x", fileName: name, destinationPath: "/tmp/x").fileCategory
        }
        XCTAssertEqual(category("app.dmg"), .apps)
        XCTAssertEqual(category("doc.pdf"), .documents)
        XCTAssertEqual(category("arsip.zip"), .archives)
        XCTAssertEqual(category("foto.JPG"), .images)
        XCTAssertEqual(category("lagu.mp3"), .music)
        XCTAssertEqual(category("film.mkv"), .videos)
        XCTAssertEqual(category("unknown.bin"), .all)
    }

    func testWebsiteHostStripsWWWAndHandlesMagnet() {
        let item = DownloadItem(urlString: "https://www.Example.com/f", fileName: "f", destinationPath: "")
        XCTAssertEqual(item.websiteHost, "Example.com")
        let magnet = DownloadItem(urlString: "magnet:?xt=abc", fileName: "m", destinationPath: "")
        XCTAssertEqual(magnet.websiteHost, "magnet")
    }

    func testRenderedFileNameTemplate() {
        let rendered = QueueManager.renderedFileName(
            template: "{date}_{site}_{title}", base: "file.zip",
            urlString: "https://www.example.com/file.zip", title: "Laporan")
        XCTAssertNotNil(rendered)
        XCTAssertTrue(rendered!.contains("example.com"))
        XCTAssertTrue(rendered!.contains("Laporan"))
        XCTAssertTrue(rendered!.hasPrefix("20")) // awalan tahun dari {date}
        XCTAssertFalse(rendered!.contains("{"))
    }

    func testRenderedFileNameEmptyTemplateReturnsNil() {
        XCTAssertNil(QueueManager.renderedFileName(
            template: "  ", base: "file", urlString: "https://a.test/file"))
    }

    // MARK: - Media

    func testMediaInfoDurationString() {
        XCTAssertEqual(MediaInfo(videoId: "1", title: "x", durationSeconds: 125).durationString, "2:05")
        XCTAssertEqual(MediaInfo(videoId: "1", title: "x", durationSeconds: 3661).durationString, "1:01:01")
        XCTAssertEqual(MediaInfo(videoId: "1", title: "x", durationSeconds: nil).durationString, "—")
    }

    func testMediaQualityFormats() {
        XCTAssertTrue(MediaQuality.q720.ytDlpFormat.contains("height<=720"))
        XCTAssertTrue(MediaQuality.best.h264Format.contains("vcodec^=avc"))
        XCTAssertTrue(MediaQuality.q1080.h264Format.contains("height<=1080"))
    }

    // MARK: - Checksum & disk

    func testExpectedChecksumParseVariants() {
        XCTAssertEqual(ExpectedChecksum.parse("md5:900150983cd24fb0d6963f7d28e17f72")?.algorithm, .md5)
        XCTAssertEqual(ExpectedChecksum.parse("sha256:abc")?.algorithm, .sha256)
        XCTAssertEqual(ExpectedChecksum.parse(String(repeating: "a", count: 64))?.algorithm, .sha256)
        XCTAssertEqual(ExpectedChecksum.parse(String(repeating: "a", count: 32))?.algorithm, .md5)
        XCTAssertNil(ExpectedChecksum.parse("not-hex"))
        XCTAssertNil(ExpectedChecksum.parse(nil))
    }

    func testExpectedChecksumAria2Value() {
        let c = ExpectedChecksum(algorithm: .sha256, hex: "ABCD")
        XCTAssertEqual(c.aria2Value, "SHA-256=abcd")
    }

    func testFileChecksumKnownVectors() throws {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("tmp/scratch/getto-tests", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(fileChecksum(path: file.path, algorithm: .md5),
                       "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(fileChecksum(path: file.path, algorithm: .sha256),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testChecksumMismatchMessage() throws {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("tmp/scratch/getto-tests", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("mismatch.txt")
        try Data("abc".utf8).write(to: file)
        XCTAssertNil(QueueManager.checksumMismatch(
            path: file.path, expectedRaw: "md5:900150983cd24fb0d6963f7d28e17f72"))
        XCTAssertNotNil(QueueManager.checksumMismatch(
            path: file.path, expectedRaw: "md5:00000000000000000000000000000000"))
    }

    func testHasEnoughDiskSpaceBoundary() {
        XCTAssertTrue(hasEnoughDiskSpace(available: 1000, required: 0))
        XCTAssertTrue(hasEnoughDiskSpace(available: 1050, required: 1000))
        XCTAssertFalse(hasEnoughDiskSpace(available: 1049, required: 1000))
    }

    // MARK: - Scheduler & retry

    func testBandwidthWindowNormal() {
        let cal = Calendar(identifier: .gregorian)
        var comps = DateComponents(); comps.hour = 12
        let noon = cal.date(from: comps)!
        XCTAssertTrue(QueueManager.isWithinBandwidthWindow(now: noon, start: 9, end: 17))
        XCTAssertFalse(QueueManager.isWithinBandwidthWindow(now: noon, start: 23, end: 7))
    }

    func testBandwidthWindowCrossesMidnight() {
        let cal = Calendar(identifier: .gregorian)
        var comps = DateComponents(); comps.hour = 2
        let night = cal.date(from: comps)!
        XCTAssertTrue(QueueManager.isWithinBandwidthWindow(now: night, start: 23, end: 7))
        XCTAssertFalse(QueueManager.isWithinBandwidthWindow(now: night, start: 7, end: 23))
        XCTAssertTrue(QueueManager.isWithinBandwidthWindow(now: night, start: 2, end: 2))
    }

    func testRetryableErrorClassification() {
        XCTAssertTrue(QueueManager.isRetryableError("timed out"))
        XCTAssertTrue(QueueManager.isRetryableError("aria2 RPC gagal"))
        XCTAssertFalse(QueueManager.isRetryableError("404 not found"))
        XCTAssertFalse(QueueManager.isRetryableError("private video"))
    }

    func testShutdownRequiresAllFinishedAndNonEmpty() {
        XCTAssertFalse(QueueManager.shouldShutdown(items: []))
        var item = DownloadItem(urlString: "https://a.test/f", fileName: "f", destinationPath: "/tmp/f")
        item.status = .completed
        XCTAssertTrue(QueueManager.shouldShutdown(items: [item]))
        item.status = .paused
        XCTAssertFalse(QueueManager.shouldShutdown(items: [item]))
    }

    // MARK: - UI helpers & state

    func testKeyHandlerEscapeAndSpace() {
        XCTAssertEqual(KeyHandler.resolve(keyCode: 53, modifiersEmpty: true, characters: nil,
                                          inTextOrControl: false, searchEmpty: true,
                                          sheetOpen: false, hasSelection: true, previewable: false),
                       .clearSelection)
        XCTAssertEqual(KeyHandler.resolve(keyCode: 49, modifiersEmpty: true, characters: " ",
                                          inTextOrControl: false, searchEmpty: true,
                                          sheetOpen: false, hasSelection: true, previewable: true),
                       .quickLook)
        XCTAssertEqual(KeyHandler.resolve(keyCode: 49, modifiersEmpty: true, characters: " ",
                                          inTextOrControl: true, searchEmpty: true,
                                          sheetOpen: false, hasSelection: true, previewable: true),
                       .none)
    }

    func testQuickLookRequiresFinishedExistingFile() {
        let missing = DownloadItem(urlString: "https://a.test/f", fileName: "f",
                                   destinationPath: "/tmp/getto-not-exists.bin")
        var completed = missing
        completed.status = .completed
        XCTAssertFalse(QuickLookService.shouldPreview(item: completed, firstResponder: nil))

        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("tmp/scratch/getto-tests/preview.txt")
        try? Data("x".utf8).write(to: dir)
        completed.destinationPath = dir.path
        XCTAssertTrue(QuickLookService.shouldPreview(item: completed, firstResponder: nil))
    }

    func testSortItemsByPriority() {
        let vm = DownloadListViewModel.shared
        let original = vm.sortOrder
        defer { vm.sortOrder = original }
        vm.sortOrder = .priority
        var high = DownloadItem(urlString: "https://a.test/h", fileName: "h", destinationPath: "")
        high.priority = 0
        var low = DownloadItem(urlString: "https://a.test/l", fileName: "l", destinationPath: "")
        low.priority = 2
        let sorted = vm.sortItems([low, high])
        XCTAssertEqual(sorted.first?.fileName, "h")
    }

    func testAppSettingsTolerantDecoding() throws {
        let json = Data("{\"maxConcurrentDownloads\": 5}".utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: json)
        XCTAssertEqual(settings.maxConcurrentDownloads, 5)
        XCTAssertEqual(settings.segmentsPerDownload, 8)
        XCTAssertEqual(settings.downloadDirectory, AppSettings.default.downloadDirectory)
    }
}
