// swift-tools-version: 6.4

import PackageDescription

let memberImportVisibilitySettings: [SwiftSetting] = [
    .enableUpcomingFeature("MemberImportVisibility")
]

let package = Package(
    name: "confluence-tools-feature",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "confluence-tools-feature", targets: ["confluence-tools-feature"])
    ],
    dependencies: [
        // zencode:package-path
        .package(name: "ZenCODE", path: "../../..")
    ],
    targets: [
        .executableTarget(
            name: "confluence-tools-feature",
            dependencies: [
                .product(name: "FeatureKit", package: "ZenCODE"),
                .product(name: "ToolCore", package: "ZenCODE")
            ],
            swiftSettings: memberImportVisibilitySettings
        ),
        .testTarget(
            name: "ConfluenceToolsTests",
            dependencies: [
                "confluence-tools-feature",
                .product(name: "FeatureKit", package: "ZenCODE"),
                .product(name: "ToolCore", package: "ZenCODE")
            ],
            swiftSettings: memberImportVisibilitySettings
        )
    ]
)
