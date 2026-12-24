// swift-tools-version: 6.0
import PackageDescription
let u: [SwiftSetting] = [.unsafeFlags(["-enable-testing"])]
let package = Package(name: "Lab", targets: [
 .systemLibrary(name: "SQLite3", path: "Stubs/CSQLite"),
 .target(name: "os", path: "Stubs/os"), .target(name: "CryptoKit", path: "Stubs/CryptoKit"), .target(name: "Accelerate", path: "Stubs/Accelerate"),
 .target(name: "CSonoKeepCodecs"), .target(name: "CoreGraphics", path: "Stubs/CoreGraphics"),
 .target(name: "SonoKeepCore", dependencies: ["SQLite3","os","CryptoKit","Accelerate","CoreGraphics"], swiftSettings: u),
 .target(name: "SonoKeepTestSupport", path: "Tests/SonoKeepTestSupport"),
 .testTarget(name: "SonoKeepCoreTests", dependencies: ["SonoKeepCore","SonoKeepTestSupport"], path: "Tests/SonoKeepCoreTests", sources: ["KilledUpgradeTests.swift","ListAndRuleRegressionTests.swift","QueueRandomOrderTests.swift","QuickAnswerTests.swift","RandomLibraryTests.swift","RandomSearchTests.swift","StrangeSongsTests.swift","PhoneSyncRuleTests.swift"]),
 .executableTarget(name: "Probe", dependencies: ["SonoKeepCore"], path: "Probe"),
], swiftLanguageModes: [.v5])
