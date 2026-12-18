import Foundation
import XCTest
@testable import TVBrowserCore

final class TVBrowserCoreTests: XCTestCase {
    func testURLResolverNavigationAndSearch() {
        switch URLResolver.resolve("github.com") {
        case .navigate(let url):
            XCTAssertEqual(url.absoluteString, "https://github.com")
        default:
            XCTFail("Expected navigation URL for github.com")
        }

        switch URLResolver.resolve("192.168.1.25:8080") {
        case .navigate(let url):
            XCTAssertEqual(url.absoluteString, "http://192.168.1.25:8080")
        default:
            XCTFail("Expected local http URL for LAN IP")
        }

        switch URLResolver.resolve("apple tv 4k review", searchEngine: .google) {
        case .search(let url, let query):
            XCTAssertEqual(query, "apple tv 4k review")
            XCTAssertTrue(url.absoluteString.hasPrefix("https://www.google.com/search?q="))
        default:
            XCTFail("Expected Google search URL")
        }

        XCTAssertEqual(URLResolver.resolve("javascript:alert(1)"), .invalid)
        XCTAssertEqual(URLResolver.resolve("   "), .invalid)
    }

    func testAdBlockEngineSubframeBlocking() {
        let engine = AdBlockEngine()
        let adURL = URL(string: "https://securepubads.g.doubleclick.net/gampad/ads")!
        let ytURL = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!

        XCTAssertTrue(engine.shouldBlock(url: adURL, isMainFrame: false))
        XCTAssertFalse(engine.shouldBlock(url: adURL, isMainFrame: true))
        XCTAssertFalse(engine.shouldBlock(url: ytURL, isMainFrame: false))
        XCTAssertFalse(engine.shouldBlock(url: adURL, isMainFrame: false, pageHost: "phim.nguonc.com", whitelistedHosts: ["nguonc.com"]))
        XCTAssertFalse(AdBlockEngine.cosmeticHideCSS.contains(".ad-container"))
        XCTAssertTrue(AdBlockEngine.youtubeCosmeticHideCSS.contains("ytd-ad-slot-renderer"))
    }

    func testCursorPhysicsClampingAndEdgeScroll() {
        let viewport = CursorViewport(width: 1920, height: 1080, topInset: 80, bottomInset: 0)
        let center = CursorPhysics.centered(in: viewport)
        XCTAssertEqual(center.x, 960, accuracy: 0.01)
        XCTAssertEqual(center.y, 580, accuracy: 0.01)

        let pushedBottom = CursorPhysics.applyMove(
            current: CursorPoint(x: 960, y: 1060),
            deltaX: 0,
            deltaY: 40,
            sensitivity: 1.0,
            viewport: viewport
        )
        XCTAssertEqual(pushedBottom.position.y, 1079, accuracy: 0.01)
        XCTAssertGreaterThan(pushedBottom.autoScrollDeltaY, 0)

        let nanMove = CursorPhysics.applyMove(
            current: center,
            deltaX: .nan,
            deltaY: .infinity,
            sensitivity: 1.0,
            viewport: viewport
        )
        XCTAssertEqual(nanMove.position, center)

        // Precision damping for slow touchpad movements (must move LESS than raw delta for tiny nudges)
        let fineNudge = CursorPhysics.applyMove(
            current: center,
            deltaX: 4,
            deltaY: 0,
            sensitivity: 1.0,
            viewport: viewport
        )
        XCTAssertLessThan(fineNudge.position.x - center.x, 4.0)
        XCTAssertGreaterThan(fineNudge.position.x - center.x, 2.5)

        // Linear D-pad step must move exact distance without runaway acceleration
        let linearStep = CursorPhysics.applyLinearStep(
            current: center,
            deltaX: 28,
            deltaY: 0,
            sensitivity: 1.0,
            viewport: viewport
        )
        XCTAssertEqual(linearStep.position.x, center.x + 28.0, accuracy: 0.01)

        XCTAssertEqual(CursorMode.smart.nextMode, .cursor)
        XCTAssertEqual(CursorMode.cursor.nextMode, .scroll)
        XCTAssertEqual(CursorMode.scroll.nextMode, .smart)
    }

    func testPersistenceStoreRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TVBrowserCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersistenceStore(baseDirectory: tempDir, maxHistoryCount: 5)
        let loadedDefaults = store.loadBookmarks()
        XCTAssertFalse(loadedDefaults.isEmpty)
        XCTAssertTrue(loadedDefaults.contains(where: { $0.urlString == "https://phim.nguonc.com/danh-sach/phim-le" }))
        XCTAssertTrue(loadedDefaults.contains(where: { $0.urlString == "https://www.tiktok.com" }))
        XCTAssertFalse(loadedDefaults.contains(where: { $0.urlString.contains("facebook.com") }))
        XCTAssertFalse(loadedDefaults.contains(where: { $0.urlString.contains("mail.google.com") }))

        // Test one-time migration from legacy saved bookmarks containing Facebook & Gmail
        let legacyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TVBrowserCoreLegacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: legacyDir) }
        let legacyStore = PersistenceStore(baseDirectory: legacyDir, maxHistoryCount: 5)
        legacyStore.saveBookmarks([
            BookmarkItem(title: "Google", urlString: "https://www.google.com"),
            BookmarkItem(title: "Facebook", urlString: "https://www.facebook.com"),
            BookmarkItem(title: "Gmail", urlString: "https://mail.google.com")
        ])
        let migrated = legacyStore.loadBookmarks()
        XCTAssertFalse(migrated.contains(where: { $0.urlString.contains("facebook.com") }))
        XCTAssertFalse(migrated.contains(where: { $0.urlString.contains("mail.google.com") }))
        XCTAssertTrue(migrated.contains(where: { $0.urlString == "https://phim.nguonc.com/danh-sach/phim-le" }))
        XCTAssertTrue(migrated.contains(where: { $0.urlString == "https://www.tiktok.com" }))

        var bookmarks = store.loadBookmarks()
        bookmarks.append(BookmarkItem(title: "Test Site", urlString: "https://example.org"))
        store.saveBookmarks(bookmarks)
        XCTAssertTrue(store.loadBookmarks().contains(where: { $0.urlString == "https://example.org" }))

        var history: [HistoryEntry] = []
        history = store.recordVisit(title: "GitHub", urlString: "https://github.com", existing: history)
        history = store.recordVisit(title: "Google", urlString: "https://www.google.com", existing: history)
        history = store.recordVisit(title: "GitHub Updated", urlString: "https://github.com", existing: history)
        XCTAssertEqual(history.count, 2)
        XCTAssertEqual(history.first?.title, "GitHub Updated")

        let session = SessionSnapshot(tabs: [TabRecord(title: "GitHub", urlString: "https://github.com", isHome: false)], activeTabID: nil)
        store.saveSession(session)
        XCTAssertEqual(store.loadSession()?.tabs.count, 1)
    }

    func testLogRingBufferFilteringAndSSE() {
        let buffer = LogRingBuffer(capacity: 50)
        buffer.append(level: .info, category: "BOOT", message: "Started")
        let err = buffer.append(level: .error, category: "WEBKIT", message: "Load failed\ncode -1009")

        XCTAssertEqual(buffer.count, 2)
        XCTAssertEqual(buffer.snapshot(minLevel: .error).count, 1)
        XCTAssertEqual(buffer.snapshot(category: "webkit").count, 1)
        XCTAssertFalse(err.message.contains("\n"))

        let sse = String(data: LogRingBuffer.sseFrame(for: err), encoding: .utf8) ?? ""
        XCTAssertTrue(sse.hasPrefix("id: \(err.id)\nevent: log\ndata: "))
        XCTAssertTrue(sse.hasSuffix("\n\n"))
    }

    func testHTTPParserAndWebSocketCodec() {
        let bodyText = "{\"url\":\"github.com\"}"
        let raw = "POST /api/navigate?tab=1 HTTP/1.1\r\nHost: tv.local:8080\r\nContent-Length: \(bodyText.utf8.count)\r\n\r\n\(bodyText)"
        let parsed = HTTPProtocol.parseRequest(from: Data(raw.utf8))
        guard case .complete(let req, let consumed) = parsed else {
            return XCTFail("Expected complete HTTP request")
        }
        XCTAssertEqual(consumed, raw.utf8.count)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.path, "/api/navigate")
        XCTAssertEqual(req.queryItems["tab"], "1")
        XCTAssertEqual(String(data: req.body, encoding: .utf8), "{\"url\":\"github.com\"}")

        // RFC 6455 official test vector for Sec-WebSocket-Accept
        let accept = HTTPProtocol.webSocketAcceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==")
        XCTAssertEqual(accept, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

        // Masked client frame containing "hi"
        let mask: [UInt8] = [0x37, 0xFA, 0x21, 0x3D]
        let rawBytes: [UInt8] = [0x81, 0x82, mask[0], mask[1], mask[2], mask[3], 0x68 ^ mask[0], 0x69 ^ mask[1]]
        let decoded = HTTPProtocol.parseWebSocketFrame(from: Data(rawBytes))
        XCTAssertEqual(decoded?.frame.opcode, 0x01)
        XCTAssertEqual(String(data: decoded?.frame.payload ?? Data(), encoding: .utf8), "hi")
    }

    func testWebVTTParserAndMediaStreamClassifier() {
        let vtt = """
        WEBVTT

        00:00:01.000 --> 00:00:04.500
        <i>Xin chào</i> Apple TV!

        00:05.000 --> 00:08.000
        Line two &amp; subtitle
        """
        let cues = WebVTTParser.parse(vtt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(WebVTTParser.activeText(at: 2.0, in: cues), "Xin chào Apple TV!")
        XCTAssertEqual(WebVTTParser.activeText(at: 6.0, in: cues), "Line two & subtitle")
        XCTAssertNil(WebVTTParser.activeText(at: 9.0, in: cues))

        let candidates = [
            MediaCandidate(urlString: "blob:https://youtube.com/1234", kind: "blob", durationSeconds: 600),
            MediaCandidate(urlString: "https://ads.doubleclick.net/preroll.mp4", kind: "mp4", durationSeconds: 15),
            MediaCandidate(urlString: "https://cdn.example.com/movie/master.m3u8", kind: "hls", durationSeconds: 5400)
        ]
        let best = MediaStreamClassifier.pickBestNativeCandidate(from: candidates)
        XCTAssertEqual(best?.urlString, "https://cdn.example.com/movie/master.m3u8")

        // Regression test for NguonC / streamc.xyz: extensionless real movie stream must beat short pre-roll ad .mp4
        let preRollAd = MediaCandidate(
            urlString: "https://raw.githubusercontent.com/example/ad/output.mp4",
            pageURLString: "https://embed1.streamc.xyz/embed.php?hash=test",
            kind: "mp4",
            source: "dom",
            durationSeconds: 18,
            currentTimeSeconds: 0
        )
        let extensionlessMovie = MediaCandidate(
            urlString: "https://embed1.streamc.xyz/eyJ0IjoiZXlKMGVYQWlPaUp3YkdGNWJHbHpkQ0lzSW1GMVpDSTZJbWgwZEhCek9pOHZaVzFpWldReA",
            pageURLString: "https://embed1.streamc.xyz/embed.php?hash=test",
            kind: "unknown",
            source: "iframe-dom",
            durationSeconds: 7800,
            currentTimeSeconds: 35
        )
        XCTAssertTrue(MediaStreamClassifier.isAVPlayerDirectPlayable(extensionlessMovie))
        let pickedMovie = MediaStreamClassifier.pickBestNativeCandidate(from: [preRollAd, extensionlessMovie])
        XCTAssertEqual(pickedMovie?.urlString, extensionlessMovie.urlString)

        // Extensionless network-only URL (not from active <video> DOM) stays excluded to avoid false positives
        let randomFetch = MediaCandidate(
            urlString: "https://api.example.com/v1/config",
            kind: "unknown",
            source: "fetch",
            durationSeconds: 0
        )
        XCTAssertFalse(MediaStreamClassifier.isAVPlayerDirectPlayable(randomFetch))

        // Image-cloaked HLS segments (e.g. vsmov .png segments) must be flagged so app uses inline MSE fullscreen
        let cloakedPlaylist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXTINF:6.006,
        https://p25.streamvsmov.com/file/abc/file-tiktok_1.png
        #EXTINF:6.006,
        https://p25.streamvsmov.com/file/abc/file-tiktok_2.png
        """
        XCTAssertTrue(MediaStreamClassifier.isHLSManifestImageCloaked(cloakedPlaylist))

        let standardPlaylist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXTINF:6.0,
        https://cdn.example.com/seg_001.ts
        #EXTINF:6.0,
        https://cdn.example.com/seg_002.ts
        """
        XCTAssertFalse(MediaStreamClassifier.isHLSManifestImageCloaked(standardPlaylist))
    }

    func testGitHubReleaseUpdaterComparisonAndParsing() {
        let json = """
        {
          "tag_name": "v1.0.2",
          "name": "TV Browser Pro v1.0.2",
          "body": "- Fix YouTube fullscreen\\n- Improve cursor speed",
          "html_url": "https://github.com/hongson117/TVBrowserPro/releases/tag/v1.0.2",
          "published_at": "2026-12-18T03:00:00Z",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "TVBrowserPro.ipa",
              "size": 4194304,
              "browser_download_url": "https://github.com/hongson117/TVBrowserPro/releases/download/v1.0.2/TVBrowserPro.ipa"
            }
          ]
        }
        """
        let data = Data(json.utf8)

        let olderCheck = GitHubReleaseParser.evaluate(
            jsonData: data,
            currentVersionString: "1.0.0",
            currentBuildNumber: 1
        )
        switch olderCheck {
        case .updateAvailable(let current, let latest):
            XCTAssertEqual(current.major, 1)
            XCTAssertEqual(latest.tagName, "v1.0.2")
            XCTAssertEqual(latest.ipaFileName, "TVBrowserPro.ipa")
            XCTAssertEqual(latest.formattedSize, "4.00 MB")
            XCTAssertNotNil(latest.ipaDownloadURL)
        default:
            XCTFail("Expected updateAvailable for 1.0.0 vs v1.0.2")
        }

        let sameCheck = GitHubReleaseParser.evaluate(
            jsonData: data,
            currentVersionString: "1.0.2",
            currentBuildNumber: 0
        )
        switch sameCheck {
        case .upToDate(_, let latest):
            XCTAssertEqual(latest.tagName, "v1.0.2")
        default:
            XCTFail("Expected upToDate for 1.0.2 vs v1.0.2")
        }

        XCTAssertTrue(SemanticVersion.parse("v1.0.0-b5")! > SemanticVersion.parse("1.0.0", buildNumber: 4)!)
    }
}
