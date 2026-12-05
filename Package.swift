// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "myCoder",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "myCoder", targets: ["myCoder"]),
        // Enforced Coding Standards: project linter, `swift run mycoder-lint`.
        .executable(name: "mycoder-lint", targets: ["MyCoderLint"])
    ],
    dependencies: [
        .package(url: "https://github.com/stephencelis/SQLite.swift.git", from: "0.15.0")
    ],
    targets: [
        .executableTarget(
            name: "myCoder",
            dependencies: [
                .product(name: "SQLite", package: "SQLite.swift")
            ],
            path: "myCoder/Sources",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "MyCoderLint",
            path: "myCoder/Lint"
        ),
        .testTarget(
            name: "myCoderTests",
            dependencies: ["myCoder", "MyCoderLint"],
            path: "myCoder/Tests"
        ),
        .testTarget(
            name: "myCoderManualTests",
            dependencies: ["myCoder"],
            path: "myCoder/ManualTests"
        )
    ]
)
