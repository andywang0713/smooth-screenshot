// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SmoothScreenshot",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "SmoothScreenshot", targets: ["SmoothScreenshot"])
    ],
    targets: [
        .target(name: "SmoothScreenshotKit"),
        .executableTarget(name: "SmoothScreenshot", dependencies: ["SmoothScreenshotKit"]),
        .testTarget(name: "SmoothScreenshotKitTests", dependencies: ["SmoothScreenshotKit"]),
        .testTarget(name: "SmoothScreenshotTests", dependencies: ["SmoothScreenshot"]),
    ]
)
