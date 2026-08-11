// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Pushctl",
    platforms: [
        .iOS(.v15),
        .macOS(.v13),
    ],
    products: [
        .library(name: "Pushctl", targets: ["Pushctl"]),
    ],
    targets: [
        .target(name: "Pushctl"),
        .testTarget(name: "PushctlTests", dependencies: ["Pushctl"]),
    ]
)
