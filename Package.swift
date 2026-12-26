// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Rush",
    platforms: [
        .macOS(.v15)
    ],
    dependencies: [
        .package(url: "https://github.com/PsychQuant/che-mcp-kit-swift.git", .upToNextMinor(from: "0.3.0"))
    ],
    targets: [
        .executableTarget(
            name: "Rush",
            dependencies: [
                .product(name: "CheMCPKit", package: "che-mcp-kit-swift")
            ],
            path: "Sources/Rush",
            exclude: ["Info.plist"],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/Rush/Info.plist"
                ])
            ]
        ),
        .testTarget(
            name: "RushTests",
            dependencies: ["Rush"],
            path: "Tests/RushTests",
            resources: [.process("Fixtures")]
        )
    ]
)
