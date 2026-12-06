// swift-tools-version: 6.0
import PackageDescription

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
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "SonoKeepMetadata",
            dependencies: ["SonoKeepCore"]
        ),
        .target(
            name: "CSonoKeepAtomics"
        ),
        .target(
            name: "SonoKeepAudio",
            dependencies: ["CSonoKeepAtomics", "SonoKeepCore", "SonoKeepMetadata"]
        ),
        .target(
            name: "SonoKeepIntegrations",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio"]
        ),
        .target(
            name: "SonoKeepUI",
            dependencies: [
                "SonoKeepCore",
                "SonoKeepMetadata",
                "SonoKeepAudio",
                "SonoKeepIntegrations"
            ]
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
            ]
        ),
        .testTarget(
            name: "SonoKeepCoreTests",
            dependencies: ["SonoKeepCore"]
        ),
        .testTarget(
            name: "SonoKeepMetadataTests",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata"]
        ),
        .testTarget(
            name: "SonoKeepAudioTests",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio"]
        ),
        .testTarget(
            name: "SonoKeepIntegrationsTests",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio", "SonoKeepIntegrations"]
        ),
        .testTarget(
            name: "SonoKeepUITests",
            dependencies: ["SonoKeepCore", "SonoKeepMetadata", "SonoKeepAudio", "SonoKeepIntegrations", "SonoKeepUI"]
        )
    ],
    swiftLanguageModes: [.v5]
)
