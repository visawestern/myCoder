// swift-tools-version: 5.9
import PackageDescription

// Equivalent to the upstream SystemSQLite trait on Apple platforms.
// Non-Apple verification also uses the system SQLite, not another Git package.
let package = Package(
    name: "SQLite.swift",
    platforms: [.iOS(.v12), .macOS(.v10_13), .watchOS(.v4), .tvOS(.v12), .visionOS(.v1)],
    products: [.library(name: "SQLite", targets: ["SQLite"])],
    targets: [
        .systemLibrary(name: "SQLite3", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .target(
            name: "SQLite",
            dependencies: [.target(name: "SQLite3", condition: .when(platforms: [.linux]))],
            exclude: ["Info.plist"],
            resources: [.copy("PrivacyInfo.xcprivacy"), .copy("LICENSE.txt")]
        )
    ]
)
