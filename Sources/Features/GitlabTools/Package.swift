// swift-tools-version: 6.4

import PackageDescription

let memberImportVisibilitySettings: [SwiftSetting] = [
    .enableUpcomingFeature("MemberImportVisibility")
]

let package = Package(
    name: "gitlab-tools",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(
            name: "gitlab-tools",
            targets: ["GitlabTools"]
        )
    ],
    dependencies: [
        // zencode:package-path
        .package(name: "ZenCODE", path: "../../..")
    ],
    targets: [
        .executableTarget(
            name: "GitlabTools",
            dependencies: [
                .product(name: "FeatureKit", package: "ZenCODE"),
                .product(name: "ToolCore", package: "ZenCODE")
            ],
            swiftSettings: memberImportVisibilitySettings
        ),
        .testTarget(
            name: "GitlabToolsTests",
            dependencies: ["GitlabTools"],
            swiftSettings: memberImportVisibilitySettings
        )
    ]
)