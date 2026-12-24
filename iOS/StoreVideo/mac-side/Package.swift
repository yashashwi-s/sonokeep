// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StudioMac",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "SonoKeep", path: "../../..")],
    targets: [
        .executableTarget(name: "StudioMac", dependencies: [
            .product(name: "SonoKeepCore", package: "SonoKeep"),
            .product(name: "SonoKeepMetadata", package: "SonoKeep"),
            .product(name: "SonoKeepSync", package: "SonoKeep"),
            .product(name: "SonoKeepIntegrations", package: "SonoKeep")
        ])
    ],
    swiftLanguageModes: [.v5]
)
