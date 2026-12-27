// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Underglow",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "UnderglowCore"),
        .executableTarget(name: "Underglow", dependencies: ["UnderglowCore"]),
        .executableTarget(name: "UnderglowCLI", dependencies: ["UnderglowCore"]),
        .testTarget(name: "UnderglowCoreTests", dependencies: ["UnderglowCore"]),
    ],
    swiftLanguageModes: [.v5]
)
