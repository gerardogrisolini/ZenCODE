// swift-tools-version: 6.4

import PackageDescription

let memberImportVisibilitySettings: [SwiftSetting] = [
    .enableUpcomingFeature("MemberImportVisibility")
]

let package = Package(
    name: "debug-tools",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(
            name: "debug-tools",
            targets: ["DebugTools"]
        )
    ],
    dependencies: [
        // zencode:package-path
        .package(name: "ZenCODE", path: "../../..")
    ],
    targets: [
        .executableTarget(
            name: "DebugTools",
            dependencies: [
                .product(name: "FeatureKit", package: "ZenCODE"),
                .product(name: "ToolCore", package: "ZenCODE")
            ],
            swiftSettings: memberImportVisibilitySettings
        ),
        .testTarget(
            name: "DebugToolsTests",
            dependencies: ["DebugTools"],
            swiftSettings: memberImportVisibilitySettings
        )
    ]
)
