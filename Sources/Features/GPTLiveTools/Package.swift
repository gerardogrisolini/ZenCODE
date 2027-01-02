// swift-tools-version: 6.4

import PackageDescription

let memberImportVisibilitySettings: [SwiftSetting] = [
    .enableUpcomingFeature("MemberImportVisibility")
]

let package = Package(
    name: "gpt-live-tools",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(
            name: "gpt-live-tools",
            targets: ["GPTLiveTools"]
        )
    ],
    dependencies: [
        // zencode:package-path
        .package(name: "ZenCODE", path: "../../.."),
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "159.0.0")
    ],
    targets: [
        .executableTarget(
            name: "GPTLiveTools",
            dependencies: [
                .product(name: "FeatureKit", package: "ZenCODE"),
                .product(name: "WebRTC", package: "WebRTC")
            ],
            swiftSettings: memberImportVisibilitySettings
        ),
        .testTarget(
            name: "GPTLiveToolsTests",
            dependencies: [
                "GPTLiveTools",
                .product(name: "FeatureKit", package: "ZenCODE"),
                .product(name: "WebRTC", package: "WebRTC")
            ],
            swiftSettings: memberImportVisibilitySettings
        )
    ]
)
