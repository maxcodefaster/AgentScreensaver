// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AgentScreensaver",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AgentScreensaver", targets: ["AgentScreensaver"])
    ],
    targets: [
        .executableTarget(
            name: "AgentScreensaver",
            path: "Sources/AgentScreensaver",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit")
            ]
        )
    ]
)
