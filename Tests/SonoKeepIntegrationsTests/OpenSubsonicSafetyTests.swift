import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

final class OpenSubsonicSafetyTests: XCTestCase {

    func testSanitizedFileExtensionDefaultsAndStripsPunctuation() {
        XCTAssertEqual(OpenSubsonicClient.sanitizedFileExtension(nil), "flac")
        XCTAssertEqual(OpenSubsonicClient.sanitizedFileExtension(""), "flac")
        XCTAssertEqual(OpenSubsonicClient.sanitizedFileExtension("../../"), "flac")
        XCTAssertEqual(OpenSubsonicClient.sanitizedFileExtension("..."), "flac")
        XCTAssertEqual(OpenSubsonicClient.sanitizedFileExtension("FLAC"), "flac")
        XCTAssertEqual(OpenSubsonicClient.sanitizedFileExtension("m4a"), "m4a")
        XCTAssertEqual(OpenSubsonicClient.sanitizedFileExtension("/../../outside.mp3"), "outsidemp3")
        XCTAssertEqual(OpenSubsonicClient.sanitizedFileExtension("wav\u{0000}bin"), "wavbin")
        XCTAssertEqual(OpenSubsonicClient.sanitizedFileExtension("éé"), "flac")
    }

    func testCacheDestinationURLsStayInsideCacheDirectory() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("sk-subsonic-cache-\(UUID().uuidString)")
        let cacheDir = base.appendingPathComponent("cache", isDirectory: true)
        let outsideDir = base.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let resolvedCache = cacheDir.standardizedFileURL.resolvingSymlinksInPath()
        let cachePrefix = resolvedCache.path.hasSuffix("/") ? resolvedCache.path : resolvedCache.path + "/"

        let normal = try OpenSubsonicClient.cacheDestinationURLs(
            forSongID: "song_01-a",
            suffix: "FLAC",
            inDirectory: cacheDir
        )
        XCTAssertEqual(normal.targetURL.lastPathComponent, "song_01-a.flac")
        XCTAssertEqual(normal.partURL.lastPathComponent, "song_01-a.flac.skpart")
        XCTAssertTrue(normal.targetURL.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(cachePrefix))

        let fallback = try OpenSubsonicClient.cacheDestinationURLs(
            forSongID: "...",
            suffix: ".",
            inDirectory: cacheDir
        )
        XCTAssertEqual(fallback.targetURL.lastPathComponent, "track.flac")
        XCTAssertTrue(fallback.targetURL.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(cachePrefix))

        let oddSuffix = try OpenSubsonicClient.cacheDestinationURLs(
            forSongID: "song1",
            suffix: "/../../outside.flac",
            inDirectory: cacheDir
        )
        XCTAssertEqual(oddSuffix.targetURL.lastPathComponent, "song1.outsideflac")
        XCTAssertTrue(oddSuffix.targetURL.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(cachePrefix))

        // Existing live symbolic link at destination pointing outside cache is rejected.
        let outsideTarget = outsideDir.appendingPathComponent("existing.flac")
        try Data("orig".utf8).write(to: outsideTarget)
        let linkedTarget = cacheDir.appendingPathComponent("linked.flac")
        try fm.createSymbolicLink(atPath: linkedTarget.path, withDestinationPath: outsideTarget.path)
        XCTAssertThrowsError(
            try OpenSubsonicClient.cacheDestinationURLs(
                forSongID: "linked",
                suffix: "flac",
                inDirectory: cacheDir
            )
        )

        // Broken symbolic link at destination is also rejected.
        let danglingTarget = cacheDir.appendingPathComponent("dangling.flac")
        try fm.createSymbolicLink(
            atPath: danglingTarget.path,
            withDestinationPath: outsideDir.appendingPathComponent("missing.flac").path
        )
        XCTAssertThrowsError(
            try OpenSubsonicClient.cacheDestinationURLs(
                forSongID: "dangling",
                suffix: "flac",
                inDirectory: cacheDir
            )
        )

        // Linked subdirectory pointing outside cache fails containment check.
        let linkedSubdir = cacheDir.appendingPathComponent("sub", isDirectory: true)
        try fm.createSymbolicLink(atPath: linkedSubdir.path, withDestinationPath: outsideDir.path)
        XCTAssertFalse(
            OpenSubsonicClient.isDestinationContained(
                linkedSubdir.appendingPathComponent("song.flac"),
                inside: cacheDir
            )
        )
        XCTAssertFalse(
            OpenSubsonicClient.isDestinationContained(
                cacheDir.appendingPathComponent("../outside/song.flac"),
                inside: cacheDir
            )
        )
    }

    func testRedirectPolicyChecksHostAndScheme() throws {
        let httpsOrigin = try XCTUnwrap(URL(string: "https://music.example.com/rest/ping"))
        let httpOrigin = try XCTUnwrap(URL(string: "http://music.example.com/rest/ping"))

        XCTAssertTrue(
            OpenSubsonicClient.shouldFollowRedirect(
                from: httpsOrigin,
                to: try XCTUnwrap(URL(string: "https://MUSIC.example.com/rest/ping.view"))
            )
        )
        XCTAssertTrue(
            OpenSubsonicClient.shouldFollowRedirect(
                from: httpOrigin,
                to: try XCTUnwrap(URL(string: "https://music.example.com/rest/ping"))
            )
        )
        XCTAssertTrue(
            OpenSubsonicClient.shouldFollowRedirect(
                from: httpOrigin,
                to: try XCTUnwrap(URL(string: "http://music.example.com/rest/ping.view"))
            )
        )
        XCTAssertFalse(
            OpenSubsonicClient.shouldFollowRedirect(
                from: httpsOrigin,
                to: try XCTUnwrap(URL(string: "http://music.example.com/rest/ping"))
            )
        )
        XCTAssertFalse(
            OpenSubsonicClient.shouldFollowRedirect(
                from: httpsOrigin,
                to: try XCTUnwrap(URL(string: "https://other.example.net/rest/ping"))
            )
        )
        XCTAssertFalse(
            OpenSubsonicClient.shouldFollowRedirect(
                from: httpsOrigin,
                to: try XCTUnwrap(URL(string: "file:///etc/hosts"))
            )
        )
    }

    func testClientInitializersSupportDefaultAndInjectedSession() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://music.example.com"))
        let defaultClient = OpenSubsonicClient(baseURL: baseURL, username: "user", password: "pw")
        XCTAssertEqual(defaultClient.baseURL, baseURL)

        let convenienceClient = try OpenSubsonicClient(
            serverURLString: "https://music.example.com",
            username: "user",
            password: "pw"
        )
        XCTAssertEqual(convenienceClient.baseURL, baseURL)

        let customClient = OpenSubsonicClient(
            baseURL: baseURL,
            username: "user",
            password: "pw",
            session: .shared
        )
        XCTAssertEqual(customClient.baseURL, baseURL)
    }

    func testCoverArtMIMETypeNormalizationAndHeaders() {
        let allowed = [
            "image/jpeg",
            "image/png",
            "image/gif",
            "image/webp",
            "image/bmp",
            "image/tiff",
            "image/heic",
            "image/avif"
        ]
        for mime in allowed {
            XCTAssertEqual(MacOpenSubsonicServer.normalizedCoverArtMIMEType(mime), mime)
            XCTAssertEqual(MacOpenSubsonicServer.normalizedCoverArtMIMEType(mime.uppercased()), mime)
            XCTAssertEqual(MacOpenSubsonicServer.normalizedCoverArtMIMEType("  \(mime); charset=binary "), mime)
        }

        let disallowed = [
            "text/html",
            "text/html; charset=utf-8",
            "image/svg+xml",
            "IMAGE/SVG+XML",
            "application/javascript",
            "application/xhtml+xml",
            "image/jpeg\r\nX-Extra: 1",
            "image/png\nX-Extra: 1",
            ""
        ]
        for mime in disallowed {
            XCTAssertEqual(
                MacOpenSubsonicServer.normalizedCoverArtMIMEType(mime),
                "application/octet-stream",
                "Expected fallback for \(mime)"
            )
        }

        XCTAssertEqual(MacOpenSubsonicServer.coverArtResponseHeaders["X-Content-Type-Options"], "nosniff")
        XCTAssertEqual(MacOpenSubsonicServer.coverArtResponseHeaders["Content-Security-Policy"], "default-src 'none'")
    }

    func testCoverArtEndpointNormalizesDisallowedTypesAndSetsHeaders() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])
        let otherBytes = Data("<svg></svg>".utf8)
        try await db.saveArtwork(hash: "jpeg-cover", mimeType: "IMAGE/JPEG; charset=utf-8", width: 10, height: 10, data: jpegBytes)
        try await db.saveArtwork(hash: "svg-cover", mimeType: "image/svg+xml", width: 10, height: 10, data: otherBytes)
        try await db.saveArtwork(hash: "html-cover", mimeType: "text/html", width: 10, height: 10, data: Data("<html></html>".utf8))

        let server = MacOpenSubsonicServer(database: db)
        let port = try await server.start(port: 0, username: "aud", password: "pw")
        defer { server.stop() }
        let client = OpenSubsonicClient(
            baseURL: URL(string: "http://127.0.0.1:\(port)")!,
            username: "aud",
            password: "pw"
        )

        let jpegURL = try XCTUnwrap(client.coverArtURL(forID: "jpeg-cover"))
        let (jpegBody, jpegResp) = try await URLSession.shared.data(from: jpegURL)
        let jpegHTTP = try XCTUnwrap(jpegResp as? HTTPURLResponse)
        XCTAssertEqual(jpegHTTP.statusCode, 200)
        XCTAssertEqual(jpegHTTP.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        XCTAssertEqual(jpegHTTP.value(forHTTPHeaderField: "X-Content-Type-Options"), "nosniff")
        XCTAssertEqual(jpegHTTP.value(forHTTPHeaderField: "Content-Security-Policy"), "default-src 'none'")
        XCTAssertEqual(jpegBody, jpegBytes)

        for coverID in ["svg-cover", "html-cover"] {
            let url = try XCTUnwrap(client.coverArtURL(forID: coverID))
            let (_, resp) = try await URLSession.shared.data(from: url)
            let http = try XCTUnwrap(resp as? HTTPURLResponse)
            XCTAssertEqual(http.statusCode, 200)
            XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream", coverID)
            XCTAssertEqual(http.value(forHTTPHeaderField: "X-Content-Type-Options"), "nosniff", coverID)
            XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Security-Policy"), "default-src 'none'", coverID)
        }
    }
}
