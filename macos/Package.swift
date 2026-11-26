// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AppGuardianMac",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "AppGuardianAgent", targets: ["AppGuardianAgent"]),
        .executable(name: "AppGuardianHelper", targets: ["AppGuardianHelper"]),
    ],
    targets: [
        .target(name: "GuardianShared", path: "Sources/Shared"),
        .target(
            name: "GuardianInventory",
            path: "Sources/Inventory",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("Security")]
        ),
        .executableTarget(
            name: "AppGuardianAgent",
            dependencies: ["GuardianShared", "GuardianInventory"],
            path: "Sources/Agent"
        ),
        .executableTarget(
            name: "AppGuardianHelper",
            dependencies: ["GuardianShared"],
            path: "Sources/Helper"
        ),
        .testTarget(
            name: "GuardianInventoryTests",
            dependencies: ["GuardianInventory"],
            path: "Tests/InventoryTests"
        ),
    ]
)