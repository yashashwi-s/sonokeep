// swift-tools-version: 6.0
import PackageDescription
let u: [SwiftSetting] = [.unsafeFlags(["-enable-testing"])]
let package = Package(name: "Lab", targets: [
 .systemLibrary(name: "SQLite3", path: "Stubs/CSQLite"),
 .target(name: "os", path: "Stubs/os"), .target(name: "CryptoKit", path: "Stubs/CryptoKit"), .target(name: "Accelerate", path: "Stubs/Accelerate"),
 .target(name: "CSonoKeepCodecs"), .target(name: "CoreGraphics", path: "Stubs/CoreGraphics"),
 .target(name: "SonoKeepCore", dependencies: ["SQLite3","os","CryptoKit","Accelerate","CoreGraphics"], swiftSettings: u),
 .target(name: "SonoKeepMetadata", dependencies: ["CSonoKeepCodecs","SonoKeepCore","os","CryptoKit","Accelerate","CoreGraphics"], swiftSettings: u),
 .target(name: "SonoKeepTestSupport", path: "Tests/SonoKeepTestSupport"),
 .executableTarget(name: "Probe", dependencies: ["SonoKeepCore"], path: "Probe"),
], swiftLanguageModes: [.v5])
