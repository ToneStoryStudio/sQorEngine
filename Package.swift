// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "sQorEngine",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    products: [
        .library(
            name: "sQorCore",
            targets: ["sQorCore"]
        ),
        .library(
            name: "sQorLeadSheet",
            targets: ["sQorLeadSheet"]
        ),
        .executable(
            name: "sqor-leadsheet",
            targets: ["sqor-leadsheet-cli"]
        ),
    ],
    targets: [
        .target(
            name: "sQorCore",
            dependencies: []
        ),
        .target(
            name: "sQorLeadSheet",
            dependencies: ["sQorCore"],
            linkerSettings: [
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "sqor-leadsheet-cli",
            dependencies: ["sQorLeadSheet", "sQorCore"]
        ),
        .testTarget(
            name: "sQorCoreTests",
            dependencies: ["sQorCore"]
        ),
        .testTarget(
            name: "sQorLeadSheetTests",
            dependencies: ["sQorLeadSheet", "sQorCore"]
        ),
    ]
)
