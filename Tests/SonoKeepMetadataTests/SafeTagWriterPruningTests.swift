import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class SafeTagWriterPruningTests: XCTestCase {

    private var tempDir: URL!
    private var writer: SafeTagWriter!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepSnapshotPruningTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        writer = SafeTagWriter(snapshotDirectory: tempDir, backupMode: .tagRegionOnly)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
        writer = nil
    }

    @discardableResult
    private func createSnapshotDir(
        id: UUID = UUID(),
        byteSize: Int,
        modificationDate: Date
    ) throws -> (id: UUID, url: URL) {
        let dir = tempDir.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payloadURL = dir.appendingPathComponent("backup.sktagbak")
        try Data(repeating: 0xAB, count: byteSize).write(to: payloadURL)
        // Set directory mtime after writing contents so directory mtime reflects our deterministic timestamp.
        try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: dir.path)
        return (id, dir)
    }

    func testPruneSnapshotsByCountRemovesOldestFirst() throws {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var created: [(id: UUID, url: URL)] = []
        for index in 0..<6 {
            let entry = try createSnapshotDir(
                byteSize: 256,
                modificationDate: baseDate.addingTimeInterval(Double(index) * 60)
            )
            created.append(entry)
        }

        let removed = writer.pruneSnapshots(
            keepingRecentTransactions: 3,
            maxTotalBytes: 10 * 1024 * 1024
        )

        XCTAssertEqual(removed, 3)
        for index in 0..<3 {
            XCTAssertFalse(FileManager.default.fileExists(atPath: created[index].url.path), "Oldest snapshot \(index) should be pruned")
        }
        for index in 3..<6 {
            XCTAssertTrue(FileManager.default.fileExists(atPath: created[index].url.path), "Recent snapshot \(index) should be preserved")
        }
    }

    func testPruneSnapshotsByByteBudgetRemovesOldestUntilWithinLimit() throws {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var created: [(id: UUID, url: URL)] = []
        for index in 0..<4 {
            let entry = try createSnapshotDir(
                byteSize: 4_096,
                modificationDate: baseDate.addingTimeInterval(Double(index) * 120)
            )
            created.append(entry)
        }

        // 4 * 4096 = 16384 bytes; budget of 9000 bytes must remove the 2 oldest so 2 * 4096 = 8192 bytes remain.
        let removed = writer.pruneSnapshots(
            keepingRecentTransactions: 10,
            maxTotalBytes: 9_000
        )

        XCTAssertEqual(removed, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: created[0].url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: created[1].url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: created[2].url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: created[3].url.path))
    }

    func testPruneSnapshotsProtectsExcludingTransactionID() throws {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let protected = try createSnapshotDir(
            byteSize: 8_192,
            modificationDate: baseDate // Oldest AND largest, would normally be pruned first
        )
        let second = try createSnapshotDir(
            byteSize: 1_024,
            modificationDate: baseDate.addingTimeInterval(60)
        )
        let third = try createSnapshotDir(
            byteSize: 1_024,
            modificationDate: baseDate.addingTimeInterval(120)
        )
        let newest = try createSnapshotDir(
            byteSize: 1_024,
            modificationDate: baseDate.addingTimeInterval(180)
        )

        let removed = writer.pruneSnapshots(
            keepingRecentTransactions: 1,
            maxTotalBytes: 2_048,
            excludingTransactionID: protected.id
        )

        XCTAssertEqual(removed, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: protected.url.path), "Excluded active transaction directory must never be pruned")
        XCTAssertTrue(FileManager.default.fileExists(atPath: protected.url.appendingPathComponent("backup.sktagbak").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: third.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newest.url.path))
    }

    func testPruneSnapshotsLeavesLooseNonDirectoryFilesUntouched() throws {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let txDir = try createSnapshotDir(byteSize: 512, modificationDate: baseDate)

        let looseFile = tempDir.appendingPathComponent("manifest-index.json")
        let loosePayload = Data("{\"keep\":true}".utf8)
        try loosePayload.write(to: looseFile)

        let anotherLoose = tempDir.appendingPathComponent("notes.txt")
        let notesPayload = Data("do not delete loose files".utf8)
        try notesPayload.write(to: anotherLoose)

        let removed = writer.pruneSnapshots(
            keepingRecentTransactions: 0,
            maxTotalBytes: 0
        )

        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: txDir.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: looseFile.path))
        XCTAssertEqual(try Data(contentsOf: looseFile), loosePayload)
        XCTAssertTrue(FileManager.default.fileExists(atPath: anotherLoose.path))
        XCTAssertEqual(try Data(contentsOf: anotherLoose), notesPayload)
    }

    func testPruneSnapshotsOnMissingOrEmptyDirectoryReturnsZero() {
        let missingDir = tempDir.appendingPathComponent("DoesNotExist", isDirectory: true)
        let missingWriter = SafeTagWriter(snapshotDirectory: missingDir, backupMode: .tagRegionOnly)
        XCTAssertEqual(missingWriter.pruneSnapshots(keepingRecentTransactions: 5, maxTotalBytes: 1024), 0)
        XCTAssertEqual(writer.pruneSnapshots(keepingRecentTransactions: 5, maxTotalBytes: 1024), 0)
    }
}
