import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

final class AutoEQCatalogTests: XCTestCase {
    func testBundledOfflineCatalogLoads8800PlusProfilesAndResolvesIntoDSP() {
        let catalog = AutoEQCatalog.shared
        XCTAssertGreaterThanOrEqual(catalog.count, 8_500, "Bundled MIT AutoEQ catalog must expose 8,500+ offline profiles")

        let hd650Results = catalog.search(query: "Sennheiser HD 650", formFactor: .overEar, limit: 10)
        XCTAssertFalse(hd650Results.isEmpty)
        let top = hd650Results[0]
        XCTAssertEqual(top.name, "Sennheiser HD 650")
        XCTAssertEqual(top.formFactor, .overEar)
        XCTAssertEqual(top.source, "oratory1990", "oratory1990 measurement should rank first")

        let resolved = HeadphoneProfile.resolve(id: top.id)
        XCTAssertNotNil(resolved)
        XCTAssertGreaterThanOrEqual(resolved?.bands.count ?? 0, 5)
        XCTAssertLessThan(resolved?.preampDb ?? 0, 0)

        let eq = EqualizerDSP(sampleRate: 48_000)
        eq.headphoneProfile = resolved
        XCTAssertEqual(eq.headphoneProfile?.id, top.id)
    }

    func testOneHeadphoneIsFoundWithoutReadingTheWholeCatalog() throws {
        let all = AutoEQCatalog.shared.entries
        let catalog = AutoEQCatalog()
        for entry in [try XCTUnwrap(all.first), all[all.count / 2], try XCTUnwrap(all.last)] {
            let found = try XCTUnwrap(catalog.profile(id: entry.id), entry.id)
            let expected = entry.toHeadphoneProfile()
            XCTAssertEqual(found.name, expected.name)
            XCTAssertEqual(found.manufacturer, expected.manufacturer)
            XCTAssertEqual(found.source, expected.source)
            XCTAssertEqual(found.preampDb, expected.preampDb)
            XCTAssertEqual(found.bands.map { [$0.frequencyHz, $0.gainDb, $0.q] }, expected.bands.map { [$0.frequencyHz, $0.gainDb, $0.q] })
            XCTAssertEqual(found.bands.map(\.filterType), expected.bands.map(\.filterType))
            XCTAssertEqual(catalog.profile(id: entry.id), found, "The same headphones keep the same bands")
        }
        XCTAssertEqual(catalog.fullLoads, 0)

        // Opening the browser asks twice at the same time.
        DispatchQueue.concurrentPerform(iterations: 4) { _ in XCTAssertEqual(catalog.count, all.count) }
        XCTAssertEqual(catalog.fullLoads, 1)
        XCTAssertNil(catalog.profile(id: "autoeq:none"))
    }

    func testFormFactorFilteringAndPopularIEMs() {
        let catalog = AutoEQCatalog.shared
        let blessing = catalog.search(query: "Moondrop Blessing 3", formFactor: .inEar, limit: 5)
        XCTAssertFalse(blessing.isEmpty)
        XCTAssertTrue(blessing.allSatisfy { $0.formFactor == .inEar })
        XCTAssertEqual(blessing[0].manufacturer, "Moondrop")

        let earbuds = catalog.search(query: "", formFactor: .earbud, limit: 10)
        XCTAssertFalse(earbuds.isEmpty)
        XCTAssertTrue(earbuds.allSatisfy { $0.formFactor == .earbud })
    }

    func testOutputDeviceMatchingMatchesRealHeadphonesAndRejectsSpeakers() {
        let catalog = AutoEQCatalog.shared

        let airpods = catalog.bestMatch(forOutputDeviceName: "Alex’s AirPods Pro")
        XCTAssertNotNil(airpods)
        XCTAssertTrue(airpods?.name.lowercased().contains("airpods pro") == true)

        let sony = catalog.bestMatch(forOutputDeviceName: "WH-1000XM5 (Hands-Free)")
        XCTAssertNotNil(sony)
        XCTAssertTrue(sony?.name.lowercased().contains("wh-1000xm5") == true)

        // Generic speakers / virtual audio sinks must NEVER trigger false headphone matches
        XCTAssertNil(catalog.bestMatch(forOutputDeviceName: "MacBook Air Speakers"))
        XCTAssertNil(catalog.bestMatch(forOutputDeviceName: "Built-in Output"))
        XCTAssertNil(catalog.bestMatch(forOutputDeviceName: "BlackHole 2ch"))
        XCTAssertNil(catalog.bestMatch(forOutputDeviceName: "Studio Display Speakers"))
        XCTAssertNil(catalog.bestMatch(forOutputDeviceName: "HDMI"))
    }
}
