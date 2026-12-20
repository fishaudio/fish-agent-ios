// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FishAgent",
    platforms: [
        .iOS(.v15),
        .macOS(.v12),
        // LiveKit's Swift SDK needs tvOS 17. It declares no visionOS version,
        // and Xcode then builds it for visionOS 26 at the lowest.
        .tvOS(.v17),
        .visionOS("26.0"),
    ],
    products: [
        .library(name: "FishAgent", targets: ["FishAgent"]),
    ],
    dependencies: [
        // 2.19.0 is the version the transport was recorded and tested against.
        // No LiveKit type appears in the public API, so an app can move to a
        // newer 2.x by itself.
        .package(url: "https://github.com/livekit/client-sdk-swift.git", from: "2.19.0"),
    ],
    targets: [
        .target(
            name: "FishAgent",
            dependencies: [.product(name: "LiveKit", package: "client-sdk-swift")],
            // Reports what Swift 6 language mode would reject, as warnings, so the
            // sources stay ready for it.
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "FishAgentTests",
            dependencies: ["FishAgent"],
            // Read from disk by the tests, through the test file's own path.
            exclude: ["Recordings", "Fixtures"]
        ),
    ]
)
