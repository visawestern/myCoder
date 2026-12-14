// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "myCoder",
    platforms: [
        // macOS 26 Tahoe — минимальная система (owner 2026-12-12).
        .macOS("26.0")
    ],
    products: [
        .library(name: "MyCoderCore", targets: ["MyCoderCore"]),
        .library(name: "MyCoderStorage", targets: ["MyCoderStorage"]),
        .library(name: "MyCoderServices", targets: ["MyCoderServices"]),
        .executable(name: "myCoder", targets: ["myCoder"]),
        // Enforced Coding Standards: project linter, `swift run mycoder-lint`.
        .executable(name: "mycoder-lint", targets: ["MyCoderLint"])
    ],
    dependencies: [
        .package(url: "https://github.com/stephencelis/SQLite.swift.git", from: "0.15.0")
    ],
    targets: [
        // Модуль 1 (раунд модулизации 2026-12-14): модели и чистая
        // логика без UI/AppKit/SQLite. Компилируется и тестируется
        // отдельно от приложения.
        .target(
            name: "MyCoderCore",
            path: "myCoder/Sources/Core"
        ),
        // Модуль 2 (раунд модулизации, план Клода): SQLite-слой —
        // единственная зависимость от SQLite в пакете.
        .target(
            name: "MyCoderStorage",
            dependencies: [
                .product(name: "SQLite", package: "SQLite.swift"),
                .byName(name: "MyCoderCore")
            ],
            path: "myCoder/Sources/Storage",
            resources: [
                .process("Resources")
            ]
        ),
        // Модуль 3 (раунд модулизации, план Клода): сеть, инструменты,
        // оркестратор, браузерный движок. Папка ServicesLayer — чтобы не
        // пересекаться с остатком папки Services в приложении.
        .target(
            name: "MyCoderServices",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage")
            ],
            path: "myCoder/Sources/ServicesLayer"
        ),
        .executableTarget(
            name: "myCoder",
            dependencies: [
                .product(name: "SQLite", package: "SQLite.swift"),
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServices")
            ],
            path: "myCoder/Sources",
            exclude: ["Core", "Storage", "ServicesLayer"]
        ),
        .executableTarget(
            name: "MyCoderLint",
            path: "myCoder/Lint"
        ),
        .testTarget(
            name: "MyCoderCoreTests",
            dependencies: [.byName(name: "MyCoderCore")],
            path: "myCoder/CoreTests"
        ),
        .testTarget(
            name: "MyCoderStorageTests",
            dependencies: [.byName(name: "MyCoderStorage"), .byName(name: "MyCoderCore")],
            path: "myCoder/StorageTests"
        ),
        .testTarget(
            name: "myCoderTests",
            dependencies: ["myCoder", "MyCoderLint", .byName(name: "MyCoderCore"), .byName(name: "MyCoderStorage"), .byName(name: "MyCoderServices")],
            path: "myCoder/Tests"
        ),
        .testTarget(
            name: "myCoderManualTests",
            dependencies: ["myCoder", .byName(name: "MyCoderCore"), .byName(name: "MyCoderStorage"), .byName(name: "MyCoderServices")],
            path: "myCoder/ManualTests"
        )
    ]
)
