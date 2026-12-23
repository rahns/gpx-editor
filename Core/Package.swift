// swift-tools-version:5.9
import PackageDescription

// The app compiles these sources directly (one module, so Foundry needs no extra step).
// The package exists so the engine can be tested on its own with `swift test`.
let package = Package(
    name: "GPXCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "GPXCore", targets: ["GPXCore"])],
    targets: [
        .target(name: "GPXCore"),
        .testTarget(name: "GPXCoreTests", dependencies: ["GPXCore"]),
    ]
)
