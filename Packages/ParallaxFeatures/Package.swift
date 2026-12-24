// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "ParallaxFeatures",
    platforms: [
        .iOS(.v27),
        .tvOS(.v27),
        // Test host only: nothing ships on macOS, but the `Packages` scheme runs these tests here.
        .macOS(.v27),
    ],
    products: [
        .library(name: "ParallaxFeatures", targets: ["ParallaxFeatures"]),
    ],
    dependencies: [
        .package(path: "../ParallaxCore"),
        .package(path: "../ParallaxJellyfin"),
        .package(path: "../ParallaxFileBrowse"),
        .package(path: "../ParallaxPlayback"),
        .package(path: "../ParallaxSubtitles"),
    ],
    targets: [
        .target(
            name: "ParallaxFeatures",
            dependencies: [
                "ParallaxCore",
                "ParallaxJellyfin",
                "ParallaxFileBrowse",
                "ParallaxPlayback",
                "ParallaxSubtitles",
            ],
            // The app target's Approachable Concurrency: a nonisolated async function runs on its
            // caller's actor unless it is `@concurrent`. Swift 6 mode already has the rest of it.
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
        .testTarget(
            name: "ParallaxFeaturesTests",
            dependencies: [
                "ParallaxFeatures",
                .product(name: "ParallaxCoreTestSupport", package: "ParallaxCore"),
                .product(name: "ParallaxFileBrowseTestSupport", package: "ParallaxFileBrowse"),
                .product(name: "ParallaxJellyfinTestSupport", package: "ParallaxJellyfin"),
                .product(name: "ParallaxPlaybackTestSupport", package: "ParallaxPlayback"),
                .product(name: "ParallaxTestPolling", package: "ParallaxCore"),
            ],
            resources: [.copy("Fixtures")],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
    ]
)
