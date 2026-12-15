// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EaveStatus",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [.library(name: "EaveStatus", targets: ["EaveStatus"]),
               .executable(name: "EavePowerHelper", targets: ["EavePowerHelper"])],
    dependencies: [.package(path: "../EaveNetworkStats")],
    targets: [
        .target(name: "DDCPrivateAPI", publicHeadersPath: "include"),
        .target(name: "PowerUIPrivateAPI", publicHeadersPath: "include"),
        .target(name: "PowerHelperProtocol"),
        .target(name: "SMCPrivateAPI", publicHeadersPath: "include", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(
            name: "EavePowerHelper",
            dependencies: ["PowerHelperProtocol", "SMCPrivateAPI"],
            linkerSettings: [.linkedFramework("Security"), .linkedFramework("IOKit")]
        ),
        // IOReport (private system library) is what the estimated CPU cluster
        // frequency is sampled with; it is not auto-linked.
        .target(name: "EaveStatus", dependencies: ["DDCPrivateAPI", "PowerUIPrivateAPI", "PowerHelperProtocol", "EaveNetworkStats"], resources: [.process("Resources")],
                linkerSettings: [.linkedLibrary("IOReport")]),
        .testTarget(name: "EavePowerHelperTests", dependencies: ["EavePowerHelper", "PowerHelperProtocol", "SMCPrivateAPI"]),
        .testTarget(name: "EaveStatusTests", dependencies: ["EaveStatus", "PowerHelperProtocol"])
    ]
)
