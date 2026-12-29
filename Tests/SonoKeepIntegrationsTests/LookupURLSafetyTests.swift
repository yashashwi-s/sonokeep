import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

final class LookupURLSafetyTests: XCTestCase {

    // MARK: - UpdateCheckerService Release URL Validation

    func testUpdateCheckerAcceptsExpectedReleaseURLs() throws {
        let validURLs = [
            "https://github.com/yashashwi-s/sonokeep/releases",
            "https://github.com/yashashwi-s/sonokeep/releases/tag/v1.3.0",
            "https://GITHUB.COM/yashashwi-s/sonokeep/releases/tag/v2.0.0-beta.1"
        ]
        for raw in validURLs {
            let json = """
            {"tag_name": "v2.0.0", "html_url": "\(raw)", "body": "Notes"}
            """.data(using: .utf8)!
            let result = try UpdateCheckerService.parseReleaseJSON(json, currentVersion: "1.0.0")
            XCTAssertEqual(result.releaseURL.absoluteString, raw)
        }
    }

    func testUpdateCheckerFallsBackForUnexpectedReleaseURLs() throws {
        let fallbackURL = UpdateCheckerService.releasesPageURL
        let rejectedURLs: [String?] = [
            nil,
            "",
            "http://github.com/yashashwi-s/sonokeep/releases/tag/v2.0.0",
            "https://example.com/yashashwi-s/sonokeep/releases/tag/v2.0.0",
            "https://github.com.example.com/yashashwi-s/sonokeep/releases/tag/v2.0.0",
            "https://github.com/other/repo/releases/tag/v2.0.0",
            "https://github.com/yashashwi-s/sonokeep/releases-extra/tag/v2.0.0",
            "https://github.com/yashashwi-s/sonokeep/releases/../../other/repo",
            "https://github.com/yashashwi-s/sonokeep/releases/%2e%2e/%2e%2e/other/repo",
            "https://user@github.com/yashashwi-s/sonokeep/releases/tag/v2.0.0",
            "https://github.com:8443/yashashwi-s/sonokeep/releases/tag/v2.0.0",
            "file:///Applications/SonoKeep.app"
        ]
        for raw in rejectedURLs {
            let htmlField = raw.map { "\"\($0)\"" } ?? "null"
            let json = """
            {"tag_name": "v2.0.0", "html_url": \(htmlField), "body": "Notes"}
            """.data(using: .utf8)!
            let result = try UpdateCheckerService.parseReleaseJSON(json, currentVersion: "1.0.0")
            XCTAssertEqual(result.releaseURL, fallbackURL, "Expected fallback for \(String(describing: raw))")
        }
    }

    // MARK: - CoverArtArchiveClient MBID, URL & MIME Validation

    func testCoverArtArchiveRejectsInvalidReleaseMBIDBeforeRequest() async {
        let mockHTTP = MockHTTPClient { req in
            XCTFail("Network should not be called for invalid MBID: \(req.url?.absoluteString ?? "")")
            return HTTPResponse(statusCode: 500, url: req.url)
        }
        let client = CoverArtArchiveClient(httpClient: mockHTTP)
        let invalidIDs = [
            "",
            "   ",
            "not-a-uuid",
            "../release-group/11111111-2222-3333-4444-555555555555",
            "11111111-2222-3333-4444-555555555555/front",
            "11111111-2222-3333-4444-555555555555?extra=1",
            "11111111222233334444555555555555"
        ]
        for badID in invalidIDs {
            XCTAssertFalse(CoverArtArchiveClient.isValidReleaseMBID(badID), badID)
            do {
                _ = try await client.fetchManifest(releaseMBID: badID)
                XCTFail("Expected invalidQuery for \(badID)")
            } catch {
                // Expected error
            }
        }
        XCTAssertTrue(mockHTTP.recordedRequests.isEmpty)
        XCTAssertTrue(CoverArtArchiveClient.isValidReleaseMBID("11111111-2222-3333-4444-555555555555"))
        XCTAssertTrue(CoverArtArchiveClient.isValidReleaseMBID("ABCDEF01-2345-6789-ABCD-EF0123456789"))
    }

    func testCoverArtArchiveNormalizedHTTPSURLRules() {
        // Allowed HTTPS URLs
        XCTAssertEqual(
            CoverArtArchiveClient.normalizedHTTPSURL(from: "https://coverartarchive.org/release/abc/1.jpg")?.absoluteString,
            "https://coverartarchive.org/release/abc/1.jpg"
        )
        XCTAssertEqual(
            CoverArtArchiveClient.normalizedHTTPSURL(from: "https://cdn.example.net/art.png")?.absoluteString,
            "https://cdn.example.net/art.png"
        )

        // HTTP upgrade only for coverartarchive.org, archive.org, and *.archive.org
        XCTAssertEqual(
            CoverArtArchiveClient.normalizedHTTPSURL(from: "http://coverartarchive.org/release/abc/1.jpg")?.absoluteString,
            "https://coverartarchive.org/release/abc/1.jpg"
        )
        XCTAssertEqual(
            CoverArtArchiveClient.normalizedHTTPSURL(from: "http://archive.org/download/item/cover.jpg")?.absoluteString,
            "https://archive.org/download/item/cover.jpg"
        )
        XCTAssertEqual(
            CoverArtArchiveClient.normalizedHTTPSURL(from: "http://ia800100.us.archive.org/1/items/cover.jpg")?.absoluteString,
            "https://ia800100.us.archive.org/1/items/cover.jpg"
        )

        // Rejected plain HTTP on other hosts and non-HTTP(S) schemes
        let rejected = [
            "http://example.com/cover.jpg",
            "http://coverartarchive.org.example.com/cover.jpg",
            "http://notarchive.org/cover.jpg",
            "http://.archive.org/cover.jpg",
            "file:///etc/hosts",
            "ftp://archive.org/cover.jpg",
            "javascript:void(0)",
            "https:///missing-host",
            ""
        ]
        for raw in rejected {
            XCTAssertNil(CoverArtArchiveClient.normalizedHTTPSURL(from: raw), "Expected nil for \(raw)")
        }
    }

    func testCoverArtArchiveDetectMimeTypeOnlyAllowsRasterTypes() {
        let unknownBytes = Data("not-an-image".utf8)
        XCTAssertEqual(
            CoverArtArchiveClient.detectMimeType(data: unknownBytes, contentTypeHeader: "image/svg+xml"),
            "image/jpeg"
        )
        XCTAssertEqual(
            CoverArtArchiveClient.detectMimeType(data: unknownBytes, contentTypeHeader: "image/svg+xml; charset=utf-8"),
            "image/jpeg"
        )
        XCTAssertEqual(
            CoverArtArchiveClient.detectMimeType(data: unknownBytes, contentTypeHeader: "text/html"),
            "image/jpeg"
        )
        XCTAssertEqual(
            CoverArtArchiveClient.detectMimeType(data: unknownBytes, contentTypeHeader: "image/webp; charset=binary"),
            "image/webp"
        )
        XCTAssertEqual(
            CoverArtArchiveClient.detectMimeType(data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), contentTypeHeader: "image/svg+xml"),
            "image/png"
        )
    }
}
