// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MyFinder",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MyFinder", targets: ["MyFinder"]),
    ],
    targets: [
        .target(
            name: "MyFinderCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "MyFinder",
            dependencies: ["MyFinderCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MyFinderCoreTests",
            dependencies: ["MyFinderCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
