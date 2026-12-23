// swift-tools-version: 6.0
import Foundation
import PackageDescription

let isMacAppStoreBuild = ProcessInfo.processInfo.environment["SONOKEEP_MAC_APP_STORE"] == "1"
// Optimised build for testing on this Mac with the local preview switch available. Never part of a store or public build.
let isLocalPreviewBuild = !isMacAppStoreBuild && ProcessInfo.processInfo.environment["SONOKEEP_LOCAL_PREVIEW"] == "1"
let sharedSwiftSettings: [SwiftSetting] = isMacAppStoreBuild ? [.define("MAC_APP_STORE")]
    : isLocalPreviewBuild ? [.define("STUDIO_PREVIEW")] : []

let package = Package(
    name: "SonoKeep",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(name: "CSonoKeepCodecs", targets: ["CSonoKeepCodecs"]),
        .library(name: "SonoKeepCore", targets: ["SonoKeepCore"]),
        .library(name: "SonoKeepMetadata", targets: ["SonoKeepMetadata"]),
        .library(name: "SonoKeepAudio", targets: ["SonoKeepAudio"]),
        .library(name: "SonoKeepSync", targets: ["SonoKeepSync"]),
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
            resources: [
                // Named file by file: codesign refuses an iOS bundle that has a folder called "Resources" in it.
                .copy("Resources/autoeq-catalog.tsv.zlib")
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .target(
            name: "SonoKeepSync",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata"],
            swiftSettings: sharedSwiftSettings,
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "SonoKeepIntegrations",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio", "SonoKeepSync"],
            swiftSettings: sharedSwiftSettings,
            linkerSettings: [
                .linkedFramework("iTunesLibrary", .when(platforms: [.macOS]))
            ]
        ),
        .target(
            name: "SonoKeepUI",
            dependencies: [
                "SonoKeepCore",
                "SonoKeepMetadata",
                "SonoKeepAudio",
                "SonoKeepSync",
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
                "SonoKeepSync",
                "SonoKeepIntegrations",
                "SonoKeepUI"
            ],
            resources: [
                .copy("Resources")
            ],
            swiftSettings: sharedSwiftSettings
        ),
        // Shared by all tests, on the iPhone too (iOS/project.yml). In no product, so never in the app.
        .target(
            name: "SonoKeepTestSupport",
            path: "Tests/SonoKeepTestSupport"
        ),
        .testTarget(
            name: "SonoKeepCoreTests",
            dependencies: ["SonoKeepTestSupport", "SonoKeepCore"],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "SonoKeepMetadataTests",
            dependencies: ["SonoKeepTestSupport", "SonoKeepCore", "SonoKeepMetadata"],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "SonoKeepAudioTests",
            dependencies: ["SonoKeepTestSupport", "SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio"],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "SonoKeepSyncTests",
            dependencies: ["SonoKeepTestSupport", "SonoKeepCore", "SonoKeepMetadata", "SonoKeepSync"],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "SonoKeepIntegrationsTests",
            dependencies: ["SonoKeepTestSupport", "SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio", "SonoKeepSync", "SonoKeepIntegrations"],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "SonoKeepUITests",
            dependencies: ["SonoKeepTestSupport", "SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio", "SonoKeepSync", "SonoKeepIntegrations", "SonoKeepUI"],
            swiftSettings: sharedSwiftSettings
        )
    ],
    swiftLanguageModes: [.v5]
)
