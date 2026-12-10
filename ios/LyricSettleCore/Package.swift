// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LyricSettleCore",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "LyricSettleCore", targets: ["LyricSettleCore"])
    ],
    targets: [
        .target(name: "LyricSettleCore"),
        .testTarget(
            name: "LyricSettleCoreTests",
            dependencies: ["LyricSettleCore"]
        )
    ]
)
