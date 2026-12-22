import Darwin
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Checking a large file must not hold the whole file in memory. iOS stops apps that do.
final class LowMemoryFileReadTests: XCTestCase {

    private static func memoryInUse() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    func testChecksumOfALargeFileUsesLittleMemory() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("large-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 400 * 1_048_576) // A sparse file: 400 MB to read, almost nothing on disk.
        try file.close()

        let before = Self.memoryInUse()
        let checksum = Task.detached { try MetadataIO.computeFileSHA256(at: url) }
        let sampler = Task.detached { () -> Double in
            var highest = 0.0
            while !Task.isCancelled {
                highest = max(highest, Self.memoryInUse())
                try? await Task.sleep(for: .milliseconds(2))
            }
            return highest
        }
        let digest = try await checksum.value
        sampler.cancel()
        let highest = await sampler.value
        XCTAssertEqual(digest.count, 64)
        XCTAssertLessThan(highest - before, 80, "Reading 400 MB took \(Int(highest - before)) MB of memory")
    }
}
