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
 .target(name: "SonoKeepSync", dependencies: ["SonoKeepCore","CryptoKit","os"], path: "LabSrc/SonoKeepSync", swiftSettings: u),
 .target(name: "SonoKeepMetadata", dependencies: ["SonoKeepCore"], path: "LabSrc/SonoKeepMetadata", swiftSettings: u),
 .target(name: "SonoKeepIntegrations", dependencies: ["SonoKeepCore","SonoKeepSync","SonoKeepMetadata"], path: "LabSrc/SonoKeepIntegrations", swiftSettings: u + [.unsafeFlags(["-strict-concurrency=complete"])]),
 .target(name: "Combine", path: "LabSrc/Combine"), .target(name: "BackgroundTasks", path: "LabSrc/BackgroundTasks"),
 .target(name: "SonoKeep", dependencies: ["SonoKeepCore","SonoKeepSync","Combine","BackgroundTasks"], path: "LabSrc/SonoKeep", swiftSettings: u),
 .testTarget(name: "LabTests", dependencies: ["SonoKeepIntegrations","SonoKeep","SonoKeepTestSupport"], path: "LabTests"),
 .executableTarget(name: "Probe", dependencies: ["SonoKeepCore"], path: "Probe"),
], swiftLanguageModes: [.v5])
