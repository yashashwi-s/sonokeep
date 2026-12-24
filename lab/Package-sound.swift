// swift-tools-version: 6.0
import PackageDescription
let u: [SwiftSetting] = [.unsafeFlags(["-enable-testing"])]
let o: [SwiftSetting] = [.unsafeFlags(["-enable-testing","-Ounchecked"])]
let package = Package(name: "Lab", targets: [
 .systemLibrary(name: "SQLite3", path: "Stubs/CSQLite"),
 .target(name: "os", path: "Stubs/os"), .target(name: "CryptoKit", path: "Stubs/CryptoKit"), .target(name: "Accelerate", path: "Stubs/Accelerate", swiftSettings: o),
 .target(name: "CSonoKeepCodecs"), .target(name: "CoreGraphics", path: "Stubs/CoreGraphics"),
 .target(name: "SonoKeepCore", dependencies: ["SQLite3","os","CryptoKit","Accelerate","CoreGraphics"], swiftSettings: u),
 .target(name: "SonoKeepTestSupport", path: "Tests/SonoKeepTestSupport"),
 .target(name: "CSonoKeepAtomics"), .target(name: "Snd", dependencies: ["CSonoKeepAtomics","SonoKeepCore","os","Accelerate"], path: "Snd", swiftSettings: o),
 .testTarget(name: "SndTests", dependencies: ["Snd","SonoKeepCore"], path: "SndTests", swiftSettings: o),
 .executableTarget(name: "Probe", dependencies: ["SonoKeepCore"], path: "Probe"),
], swiftLanguageModes: [.v5])
