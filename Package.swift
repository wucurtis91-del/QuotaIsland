// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IslandPals",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "PalsCore",
            path: "Sources/PalsCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "IslandPals",
            dependencies: ["PalsCore"],
            path: "Sources/IslandPals",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "islandpals-hook",
            dependencies: ["PalsCore"],
            path: "Sources/islandpals-hook",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "IslandPalsTests",
            dependencies: ["IslandPals", "PalsCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "IslandPalsWidgetExtension",
            dependencies: ["PalsCore"],
            path: "Sources/IslandPalsWidget",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"]),
                .linkedFramework("WidgetKit"),
                .linkedFramework("SwiftUI"),
            ]
        ),
    ]
)
