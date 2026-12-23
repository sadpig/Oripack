// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Oripack",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "OripackSwift", targets: ["OripackSwift"]),
        .library(name: "OripackArchive", targets: ["OripackArchive"]),
        .executable(name: "OripackBench", targets: ["OripackBench"]),
        .executable(name: "OripackApp", targets: ["OripackApp"]),
        .executable(name: "OripackCLI", targets: ["OripackCLI"])
    ],
    dependencies: [
        // STRICT ZERO-THIRD-PARTY-LIB RULE: No external dependencies allowed.
    ],
    targets: [
        .target(
            name: "OripackCore",
            dependencies: [],
            path: "Sources/OripackCore",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(
                    ["-O3", "-fno-strict-aliasing", "-Wall", "-Wextra"],
                    .when(configuration: .release)
                ),
                .unsafeFlags(
                    ["-O2", "-fno-strict-aliasing", "-Wall", "-Wextra"],
                    .when(configuration: .debug)
                )
            ]
        ),
        .target(
            name: "OripackSwift",
            dependencies: ["OripackCore"],
            path: "Sources/OripackSwift"
        ),
        .target(
            name: "OripackArchive",
            dependencies: ["OripackSwift", "OripackCore"],
            path: "Sources/OripackArchive"
        ),
        .executableTarget(
            name: "OripackBench",
            dependencies: ["OripackSwift", "OripackArchive", "OripackCore"],
            path: "Sources/OripackBench"
        ),
        .executableTarget(
            name: "OripackApp",
            dependencies: ["OripackSwift", "OripackArchive"],
            path: "Sources/OripackApp"
        ),
        .executableTarget(
            name: "OripackCLI",
            dependencies: ["OripackSwift", "OripackArchive"],
            path: "Sources/OripackCLI"
        ),
        .testTarget(
            name: "OripackTests",
            dependencies: ["OripackSwift", "OripackArchive", "OripackCore"],
            path: "Tests/OripackTests"
        )
    ],
    cLanguageStandard: .c17
)
