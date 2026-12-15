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
        .library(name: "MyCoderUI", targets: ["MyCoderUI"]),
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
        // Модуль 4 (раунд модулизации, план Клода): UI-слой — Views,
        // Theme, AppState-склейка и API-мост. Папка UILayer — чтобы не
        // пересекаться с остатком Services в приложении (транш B).
        .target(
            name: "MyCoderUI",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServices")
            ],
            path: "myCoder/Sources/UILayer"
        ),
        .executableTarget(
            name: "myCoder",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServices"),
                .byName(name: "MyCoderUI")
            ],
            path: "myCoder/Sources/AppEntry"
        ),
        .executableTarget(
            name: "MyCoderLint",
            path: "myCoder/Lint"
        ),
        // Общие помощники тестов без зависимостей (поиск корня репозитория,
        // потокобезопасная коробка). Обычная библиотека, а не тестовая цель:
        // тестовые цели не могут зависеть друг от друга.
        .target(
            name: "MyCoderTestSupport",
            path: "myCoder/TestSupport/Common"
        ),
        // Изолированная тестовая база (scratch-home), нужна тестам Storage и выше.
        .target(
            name: "MyCoderStorageTestSupport",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage")
            ],
            path: "myCoder/TestSupport/Storage"
        ),
        // Тесты по модулям (2026-12-15): каждая цель собирается только со
        // своим модулем и модулями ниже, без UI и приложения.
        .testTarget(
            name: "MyCoderCoreTests",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderTestSupport")
            ],
            path: "myCoder/CoreTests"
        ),
        .testTarget(
            name: "MyCoderStorageTests",
            dependencies: [
                .product(name: "SQLite", package: "SQLite.swift"),
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderTestSupport"),
                .byName(name: "MyCoderStorageTestSupport")
            ],
            path: "myCoder/StorageTests"
        ),
        .testTarget(
            name: "MyCoderServicesTests",
            dependencies: [
                .product(name: "SQLite", package: "SQLite.swift"),
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServices"),
                .byName(name: "MyCoderTestSupport"),
                .byName(name: "MyCoderStorageTestSupport")
            ],
            path: "myCoder/ServicesTests"
        ),
        .testTarget(
            name: "MyCoderLintTests",
            dependencies: ["MyCoderLint"],
            path: "myCoder/LintTests"
        ),
        // UI, AppState, вьюхи и приложение целиком.
        .testTarget(
            name: "myCoderTests",
            dependencies: [
                "myCoder",
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServices"),
                .byName(name: "MyCoderUI"),
                .byName(name: "MyCoderTestSupport"),
                .byName(name: "MyCoderStorageTestSupport")
            ],
            path: "myCoder/Tests"
        ),
        .testTarget(
            name: "myCoderManualTests",
            dependencies: ["myCoder", .byName(name: "MyCoderCore"), .byName(name: "MyCoderStorage"), .byName(name: "MyCoderServices"), .byName(name: "MyCoderUI")],
            path: "myCoder/ManualTests"
        )
    ]
)
