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
        .target(
            name: "GuardianInstaller",
            dependencies: ["GuardianShared", "GuardianInventory"],
            path: "Sources/Installer"
        ),
        .executableTarget(
            name: "AppGuardianAgent",
            dependencies: ["GuardianShared", "GuardianInventory", "GuardianInstaller"],
            path: "Sources/Agent"
        ),
        .executableTarget(
            name: "AppGuardianHelper",
            dependencies: ["GuardianShared", "GuardianInstaller"],
            path: "Sources/Helper"
        ),
        .testTarget(
            name: "GuardianInventoryTests",
            dependencies: ["GuardianInventory", "GuardianShared", "GuardianInstaller"],
            path: "Tests/InventoryTests"
        ),
    ]
)