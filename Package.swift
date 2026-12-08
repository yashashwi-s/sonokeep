// swift-tools-version: 6.0
import Foundation
import PackageDescription

let isMacAppStoreBuild = ProcessInfo.processInfo.environment["SONOKEEP_MAC_APP_STORE"] == "1"
let sharedSwiftSettings: [SwiftSetting] = isMacAppStoreBuild ? [.define("MAC_APP_STORE")] : []

let package = Package(
    name: "SonoKeep",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SonoKeepCore", targets: ["SonoKeepCore"]),
        .library(name: "SonoKeepMetadata", targets: ["SonoKeepMetadata"]),
        .library(name: "SonoKeepAudio", targets: ["SonoKeepAudio"]),
        .library(name: "SonoKeepIntegrations", targets: ["SonoKeepIntegrations"]),
        .library(name: "SonoKeepUI", targets: ["SonoKeepUI"]),
        .executable(name: "SonoKeepApp", targets: ["SonoKeepApp"])
    ],
    targets: [
        .target(
            name: "SonoKeepCore",
            swiftSettings: sharedSwiftSettings,
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "CSonoKeepCodecs"
        ),
        .target(
            name: "SonoKeepMetadata",
            dependencies: ["CSonoKeepCodecs", "SonoKeepCore"],
            swiftSettings: sharedSwiftSettings
        ),
        .target(
            name: "CSonoKeepAtomics"
        ),
        .target(
            name: "SonoKeepAudio",
            dependencies: ["CSonoKeepAtomics", "CSonoKeepCodecs", "SonoKeepCore", "SonoKeepMetadata"],
            swiftSettings: sharedSwiftSettings
        ),
        .target(
            name: "SonoKeepIntegrations",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio"],
            swiftSettings: sharedSwiftSettings,
            linkerSettings: [
                .linkedFramework("iTunesLibrary")
            ]
        ),
        .target(
            name: "SonoKeepUI",
            dependencies: [
                "SonoKeepCore",
                "SonoKeepMetadata",
                "SonoKeepAudio",
                "SonoKeepIntegrations"
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .executableTarget(
            name: "SonoKeepApp",
            dependencies: [
                "SonoKeepCore",
                "SonoKeepMetadata",
                "SonoKeepAudio",
                "SonoKeepIntegrations",
                "SonoKeepUI"
            ],
            resources: [
                .copy("Resources")
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "SonoKeepCoreTests",
            dependencies: ["SonoKeepCore"],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "SonoKeepMetadataTests",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata"],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "SonoKeepAudioTests",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio"],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "SonoKeepIntegrationsTests",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio", "SonoKeepIntegrations"],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "SonoKeepUITests",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio", "SonoKeepIntegrations", "SonoKeepUI"],
            swiftSettings: sharedSwiftSettings
        )
    ],
    swiftLanguageModes: [.v5]
)
