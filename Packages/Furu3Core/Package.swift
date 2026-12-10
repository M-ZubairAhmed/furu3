// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Furu3Core",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Furu3Core", targets: ["Furu3Core"]),
    ],
    targets: [
        .target(name: "Furu3Core"),
        .testTarget(name: "Furu3CoreTests", dependencies: ["Furu3Core"]),
    ]
)
