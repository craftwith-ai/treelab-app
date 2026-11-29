// swift-tools-version: 6.0

import PackageDescription

// Treelab's own package: the app reads the state lab writes for it and acts through lab's
// commands (the "brain" stays in lab, a separate private program). Leaf package, no cmux
// dependency, so upstream merges never touch it.
let package = Package(
    name: "TreelabLanes",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "TreelabLanes", targets: ["TreelabLanes"]),
        .library(name: "TreelabLanesUI", targets: ["TreelabLanesUI"]),
        .library(name: "TreelabGinkgo", targets: ["TreelabGinkgo"]),
        .library(name: "TreelabAccount", targets: ["TreelabAccount"]),
        .library(name: "TreelabTheme", targets: ["TreelabTheme"]),
    ],
    targets: [
        .target(
            name: "TreelabLanes",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
        // Ginkgo.app's direct channel (contract v1): a local socket of the same user, no network,
        // no sound. Kept apart so the lanes brain keeps 0 socket.
        .target(
            name: "TreelabGinkgo",
            dependencies: ["TreelabLanes"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
        // The account and settings brain (account contract v1): reads `lab app account` and
        // `lab app ginkgo`, acts through lab's commands. No interface, no network, no timer.
        .target(
            name: "TreelabAccount",
            dependencies: ["TreelabLanes"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
        // Treelab's themes (theme file format 1): read and checked theme files (colors and shapes,
        // no code, no image, no link), the four built-in ones, the person's installed ones and
        // their choice. No interface, no network.
        .target(
            name: "TreelabTheme",
            resources: [
                .copy("Themes"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
        .target(
            name: "TreelabLanesUI",
            dependencies: ["TreelabLanes", "TreelabGinkgo", "TreelabAccount", "TreelabTheme"],
            resources: [
                .process("Resources"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
        .testTarget(
            name: "TreelabGinkgoTests",
            dependencies: ["TreelabGinkgo", "TreelabLanes"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "TreelabLanesUITests",
            dependencies: ["TreelabLanesUI", "TreelabGinkgo", "TreelabLanes", "TreelabAccount", "TreelabTheme"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "TreelabAccountTests",
            dependencies: ["TreelabAccount", "TreelabLanes"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "TreelabThemeTests",
            dependencies: ["TreelabTheme"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "TreelabLanesTests",
            dependencies: ["TreelabLanes"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
    ]
)
