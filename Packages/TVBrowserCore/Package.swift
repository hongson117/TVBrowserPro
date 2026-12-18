// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TVBrowserCore",
    platforms: [
        .tvOS(.v17),
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "TVBrowserCore",
            targets: ["TVBrowserCore"]
        )
    ],
    targets: [
        .target(
            name: "TVBrowserCore",
            path: "Sources/TVBrowserCore"
        ),
        .testTarget(
            name: "TVBrowserCoreTests",
            dependencies: ["TVBrowserCore"],
            path: "Tests/TVBrowserCoreTests"
        )
    ]
)
