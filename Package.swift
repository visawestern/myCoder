// swift-tools-version: 6.0
import PackageDescription

let swift6OptInSettings: [SwiftSetting] = [.swiftLanguageMode(.v6)]
// Incremental objects belong to the app's no-WMO Release script only.
// Keep the compile flag off vendor, test, linter and ordinary package invocations;
// passing it globally also sends it to the link driver.
let incrementalAppReleaseSettings: [SwiftSetting] =
    Context.environment["MYCODER_INCREMENTAL_RELEASE"] == "1"
        ? [.unsafeFlags(["-incremental"], .when(configuration: .release))]
        : []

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
        .package(path: "vendor/SQLite.swift")
    ],
    targets: [
        // Модуль 1 (раунд модулизации 2026-12-14): модели и чистая
        // логика без UI/AppKit/SQLite. Компилируется и тестируется
        // отдельно от приложения.
        .target(
            name: "MyCoderCore",
            path: "myCoder/Sources/Core",
            swiftSettings: swift6OptInSettings + incrementalAppReleaseSettings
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
            ],
            swiftSettings: swift6OptInSettings + incrementalAppReleaseSettings
        ),
        // Нижний модуль Services: консоль генерации, файловые логи чатов
        // и аудит хранилища. Не зависит от остального Services.
        .target(
            name: "MyCoderServicesLogging",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage")
            ],
            path: "myCoder/Sources/ServicesLogging",
            // Книга улучшений, п. 4.1: строгая проверка конкурентности
            // включается по модулям, начиная с самого маленького (Swift 6
            // language mode недоступен при manifest 5.9).
            swiftSettings: swift6OptInSettings + incrementalAppReleaseSettings
        ),
        // Фоновые задачи, concurrency-примитивы, защита shell-команд и
        // базовые примитивы инструментов. Не зависит от остального Services.
        .target(
            name: "MyCoderServicesExecution",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage")
            ],
            path: "myCoder/Sources/ServicesExecution",
            // Книга улучшений, п. 4.1: строгая проверка конкурентности
            // включается по модулям.
            swiftSettings: swift6OptInSettings + incrementalAppReleaseSettings
        ),
        // Модуль 3 (раунд модулизации, план Клода): сеть, инструменты,
        // оркестратор, браузерный движок. Папка ServicesLayer — чтобы не
        // пересекаться с остатком папки Services в приложении.
        .target(
            name: "MyCoderServices",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServicesExecution"),
                .byName(name: "MyCoderServicesLogging")
            ],
            path: "myCoder/Sources/ServicesLayer",
            swiftSettings: incrementalAppReleaseSettings
        ),
        // Модуль 4 (раунд модулизации, план Клода): UI-слой — Views,
        // Theme, AppState-склейка и API-мост. Папка UILayer — чтобы не
        // пересекаться с остатком Services в приложении (транш B).
        .target(
            name: "MyCoderUI",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServices"),
                .byName(name: "MyCoderServicesExecution"),
                .byName(name: "MyCoderServicesLogging")
            ],
            path: "myCoder/Sources/UILayer",
            swiftSettings: incrementalAppReleaseSettings
        ),
        .executableTarget(
            name: "myCoder",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServices"),
                .byName(name: "MyCoderServicesExecution"),
                .byName(name: "MyCoderServicesLogging"),
                .byName(name: "MyCoderUI")
            ],
            path: "myCoder/Sources/AppEntry",
            swiftSettings: swift6OptInSettings + incrementalAppReleaseSettings
        ),
        .executableTarget(
            name: "MyCoderLint",
            path: "myCoder/Lint",
            swiftSettings: swift6OptInSettings
        ),
        // Общие помощники тестов без зависимостей (поиск корня репозитория,
        // потокобезопасная коробка). Обычная библиотека, а не тестовая цель:
        // тестовые цели не могут зависеть друг от друга.
        .target(
            name: "MyCoderTestSupport",
            path: "myCoder/TestSupport/Common",
            swiftSettings: swift6OptInSettings
        ),
        // Изолированная тестовая база (scratch-home), нужна тестам Storage и выше.
        .target(
            name: "MyCoderStorageTestSupport",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage")
            ],
            path: "myCoder/TestSupport/Storage",
            swiftSettings: swift6OptInSettings
        ),
        // Тесты по модулям (2026-12-15): каждая цель собирается только со
        // своим модулем и модулями ниже, без UI и приложения.
        .testTarget(
            name: "MyCoderCoreTests",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderTestSupport")
            ],
            path: "myCoder/CoreTests",
            swiftSettings: swift6OptInSettings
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
            path: "myCoder/StorageTests",
            swiftSettings: swift6OptInSettings
        ),
        .testTarget(
            name: "MyCoderServicesLoggingTests",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServicesLogging"),
                .byName(name: "MyCoderTestSupport")
            ],
            path: "myCoder/ServicesLoggingTests",
            swiftSettings: swift6OptInSettings
        ),
        .testTarget(
            name: "MyCoderServicesExecutionTests",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServicesExecution"),
                .byName(name: "MyCoderTestSupport")
            ],
            path: "myCoder/ServicesExecutionTests",
            swiftSettings: swift6OptInSettings
        ),
        // Focused passive service/display tests; no AppEntry or UI target.
        // RepoRoot helpers only read the checked-out source for existing contracts.
        .testTarget(
            name: "MyCoderPassiveServicesTests",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServices"),
                .byName(name: "MyCoderTestSupport")
            ],
            path: "myCoder/PassiveServicesTests"
        ),
        .testTarget(
            name: "MyCoderServicesTests",
            dependencies: [
                .product(name: "SQLite", package: "SQLite.swift"),
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServices"),
                .byName(name: "MyCoderServicesExecution"),
                .byName(name: "MyCoderServicesLogging"),
                .byName(name: "MyCoderTestSupport"),
                .byName(name: "MyCoderStorageTestSupport")
            ],
            path: "myCoder/ServicesTests"
        ),
        .testTarget(
            name: "MyCoderLintTests",
            dependencies: ["MyCoderLint"],
            path: "myCoder/LintTests",
            swiftSettings: swift6OptInSettings
        ),
        // Passive scene/feed geometry and private render-pool fixtures.
        // This suite links UI and its libraries, never the AppEntry executable.
        // Each fixture lives exclusively in PassiveUITests.
        .testTarget(
            name: "MyCoderPassiveUITests",
            dependencies: [
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServices"),
                .byName(name: "MyCoderUI"),
                .byName(name: "MyCoderTestSupport")
            ],
            path: "myCoder/PassiveUITests"
        ),
        // UI, AppState, вьюхи и приложение целиком.
        .testTarget(
            name: "myCoderTests",
            dependencies: [
                "myCoder",
                .byName(name: "MyCoderCore"),
                .byName(name: "MyCoderStorage"),
                .byName(name: "MyCoderServices"),
                .byName(name: "MyCoderServicesExecution"),
                .byName(name: "MyCoderServicesLogging"),
                .byName(name: "MyCoderUI"),
                .byName(name: "MyCoderTestSupport"),
                .byName(name: "MyCoderStorageTestSupport")
            ],
            path: "myCoder/Tests"
        ),
        .testTarget(
            name: "myCoderManualTests",
            dependencies: ["myCoder", .byName(name: "MyCoderCore"), .byName(name: "MyCoderStorage"), .byName(name: "MyCoderServices"), .byName(name: "MyCoderUI")],
            path: "myCoder/ManualTests",
            swiftSettings: swift6OptInSettings
        )
    ],
    swiftLanguageModes: [.v5]
)
// User-opened standalone QA host; absent from the ordinary build graph.
// It links the actual passive controls, never the AppEntry executable.
if Context.environment["MYCODER_PASSIVE_SETTINGS_QA"] == "1",
   Context.environment["MYCODER_SCOPED_TEST_TARGET"] == nil {
    package.products.append(.executable(
        name: "mycoder-passive-settings-qa", targets: ["MyCoderPassiveSettingsQA"]
    ))
    package.targets.append(.executableTarget(
        name: "MyCoderPassiveSettingsQA",
        dependencies: [
            .byName(name: "MyCoderCore"),
            .byName(name: "MyCoderServices"),
            .byName(name: "MyCoderUI")
        ],
        path: "myCoder/QATools/PassiveSettings",
        swiftSettings: swift6OptInSettings
    ))
}

// Standalone synthetic visible-window QA only; absent from normal app builds.
if Context.environment["MYCODER_PASSIVE_LAZY_VIEWPORT_QA"] == "1",
   Context.environment["MYCODER_SCOPED_TEST_TARGET"] == nil {
    package.products.append(.executable(
        name: "mycoder-passive-lazy-viewport-qa", targets: ["MyCoderPassiveLazyViewportQA"]
    ))
    package.targets.append(.executableTarget(
        name: "MyCoderPassiveLazyViewportQA",
        dependencies: [
            .byName(name: "MyCoderCore"),
            .byName(name: "MyCoderStorage"),
            .byName(name: "MyCoderServices"),
            .byName(name: "MyCoderUI")
        ],
        path: "myCoder/QATools/PassiveLazyViewport"
    ))
}

// Optional, isolated graph for scripts/test-module.sh. Keep the package name
// stable so Bundle.module paths and test discovery identities do not change.
if let scope = Context.environment["MYCODER_SCOPED_TEST_TARGET"] {
    let targets = Dictionary(uniqueKeysWithValues: package.targets.map { ($0.name, $0) })
    guard scope != "myCoderManualTests", targets[scope]?.type == .test else {
        fatalError("Not an automatic test target: \(scope)")
    }
    var reachable = Set<String>()
    var pending = [scope]
    while let name = pending.popLast() {
        guard let target = targets[name], reachable.insert(name).inserted else { continue }
        for dependency in target.dependencies {
            switch dependency {
            case let .targetItem(name, _), let .byNameItem(name, _):
                pending.append(name)
            default:
                break // SwiftPM resolves external package products.
            }
        }
    }
    package.targets.removeAll { !reachable.contains($0.name) }
    if !reachable.contains("MyCoderStorage") { package.dependencies = [] }
    package.products = []
}

// Standalone synthetic project-removal system alert QA; never in ordinary builds.
if Context.environment["MYCODER_R02_SYSTEM_ALERT_QA"] == "1",
   Context.environment["MYCODER_SCOPED_TEST_TARGET"] == nil {
    package.products.append(.executable(
        name: "mycoder-r02-system-alert-qa", targets: ["MyCoderProjectDeletionSystemAlertQA"]
    ))
    package.targets.append(.executableTarget(
        name: "MyCoderProjectDeletionSystemAlertQA",
        dependencies: [
            .byName(name: "MyCoderCore"),
            .byName(name: "MyCoderStorage"),
            .byName(name: "MyCoderServices"),
            .byName(name: "MyCoderUI")
        ],
        path: "myCoder/QATools/ProjectDeletionSystemAlert"
    ))
}
