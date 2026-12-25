// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "SonoKeep", targets: [
 .systemLibrary(name: "SQLite3", path: "shim/SQLite3"),
 .target(name: "os", path: "shim/os"),
 .target(name: "Accelerate", path: "shim/Accelerate"),
 .target(name: "CoreGraphics", path: "shim/CoreGraphics"),
 .target(name: "SonoKeepCore", dependencies: ["SQLite3","os","Accelerate","CoreGraphics"], swiftSettings: [.swiftLanguageMode(.v5)]),
 .testTarget(name: "SonoKeepCoreTests", dependencies: ["SonoKeepCore"]),
])
