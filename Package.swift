// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FishAgent",
    platforms: [
        .iOS(.v15),
        // The SDK is for iOS. macOS is declared so `swift build` and `swift test`
        // run the platform-independent core on a development machine and in CI.
        .macOS(.v12),
    ],
    products: [
        .library(name: "FishAgent", targets: ["FishAgent"]),
    ],
    targets: [
        .target(
            name: "FishAgent"
        ),
        .testTarget(
            name: "FishAgentTests",
            dependencies: ["FishAgent"],
            // Read from disk by the tests, through the test file's own path.
            exclude: ["Fixtures"]
        ),
    ]
)
