// swift-tools-version: 6.4

import PackageDescription

let memberImportVisibilitySettings: [SwiftSetting] = [
    .enableUpcomingFeature("MemberImportVisibility")
]

let package = Package(
    name: "macos-tools-feature",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(
            name: "macos-tools-feature",
            targets: ["MacosTools"]
        )
    ],
    dependencies: [
        // zencode:package-path
        .package(name: "ZenCODE", path: "../../..")
    ],
    targets: [
        .executableTarget(
            name: "MacosTools",
            dependencies: [
                .product(name: "FeatureKit", package: "ZenCODE"),
                .product(name: "ToolCore", package: "ZenCODE")
            ],
            swiftSettings: memberImportVisibilitySettings
        ),
        .testTarget(
            name: "MacosToolsTests",
            dependencies: [
                "MacosTools",
                .product(name: "FeatureKit", package: "ZenCODE"),
                .product(name: "ToolCore", package: "ZenCODE")
            ],
            swiftSettings: memberImportVisibilitySettings
        )
    ]
)