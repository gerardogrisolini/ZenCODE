// swift-tools-version: 6.4

import PackageDescription

let memberImportVisibilitySettings: [SwiftSetting] = [
    .enableUpcomingFeature("MemberImportVisibility")
]

let package = Package(
    name: "swift-tools-feature",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "swift-tools-feature", targets: ["swift-tools-feature"])
    ],
    dependencies: [
        // zencode:package-path
        .package(name: "ZenCODE", path: "../../..")
    ],
    targets: [
        .target(name: "SwiftIndexReader", linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
        .executableTarget(
            name: "swift-tools-feature",
            dependencies: [
                .product(name: "FeatureKit", package: "ZenCODE"),
                "SwiftIndexReader",
                .product(name: "ToolCore", package: "ZenCODE")
            ],
            swiftSettings: memberImportVisibilitySettings
        ),
        .testTarget(
            name: "SwiftToolsTests",
            dependencies: [
                "swift-tools-feature",
                .product(name: "FeatureKit", package: "ZenCODE"),
                .product(name: "ToolCore", package: "ZenCODE")
            ],
            swiftSettings: memberImportVisibilitySettings
        )
    ]
)
