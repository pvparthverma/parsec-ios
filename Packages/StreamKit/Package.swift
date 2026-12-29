// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StreamKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "StreamKit", targets: ["StreamKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "159.0.0")
    ],
    targets: [
        .target(
            name: "StreamKit",
            dependencies: [.product(name: "WebRTC", package: "WebRTC")]
        ),
        // A pretend PC, for tests and for trying the app without a real one.
        .target(
            name: "FakePC",
            dependencies: ["StreamKit", .product(name: "WebRTC", package: "WebRTC")]
        ),
        .executableTarget(name: "fakepc-cli", dependencies: ["FakePC"]),
        .testTarget(name: "StreamKitTests", dependencies: ["StreamKit", "FakePC"]),
    ],
    // WebRTC's Objective-C callbacks predate strict concurrency. StreamClient
    // confines its state to one serial queue instead.
    swiftLanguageModes: [.v5]
)
