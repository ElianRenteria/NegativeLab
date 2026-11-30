// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NegativeLab",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "NegativeLabCore", targets: ["NegativeLabCore"]),
        .executable(name: "NegativeLab", targets: ["NegativeLab"]),
    ],
    targets: [
        .target(name: "NegativeLabCore"),
        .executableTarget(name: "NegativeLab", dependencies: ["NegativeLabCore"]),
        .testTarget(name: "NegativeLabCoreTests", dependencies: ["NegativeLabCore"]),
    ],
    swiftLanguageModes: [.v5]
)
