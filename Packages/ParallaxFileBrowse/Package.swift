// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ParallaxFileBrowse",
    platforms: [
        .iOS(.v26),
        .tvOS(.v26),
        // Test host only: nothing ships on macOS, but the `Packages` scheme runs these tests here.
        .macOS(.v26),
    ],
    products: [
        .library(name: "ParallaxFileBrowse", targets: ["ParallaxFileBrowse"]),
        .library(name: "ParallaxFileBrowseTestSupport", targets: ["ParallaxFileBrowseTestSupport"]),
    ],
    dependencies: [
        .package(path: "../ParallaxCore"),
        // libsmb2 (LGPL-2.1), linked dynamically. SwiftSMB is used only as the packaging of the C
        // library, the way FFmpegBuild packages FFmpeg; none of its Swift is imported.
        .package(url: "https://github.com/RuiNelson/SwiftSMB", exact: "5.3.0"),
    ],
    targets: [
        .target(
            name: "ParallaxFileBrowse",
            dependencies: ["ParallaxCore", .product(name: "libsmb2", package: "SwiftSMB")],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "ParallaxFileBrowseTestSupport",
            dependencies: [
                "ParallaxFileBrowse",
                .product(name: "ParallaxCoreTestSupport", package: "ParallaxCore"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "ParallaxFileBrowseTests",
            dependencies: [
                "ParallaxFileBrowse",
                "ParallaxFileBrowseTestSupport",
                .product(name: "ParallaxCoreTestSupport", package: "ParallaxCore"),
            ],
            resources: [.copy("Fixtures")],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
