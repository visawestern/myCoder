import Foundation

import MyCoderCore
import MyCoderStorage
/// Finds a project's own icon (favicon/logo) in its root folder.
///
/// Rules (user directive 2026-11-12):
/// - the project root is scanned first, then a small whitelist of standard
///   project subfolders (`assets`, `public`, `static`, `Resources`, `img`,
///   `images`) — each only at depth 1, never recursed further;
/// - `node_modules`, vendored dependencies, submodules and any other folder
///   are never searched — the icon must belong to the project itself;
/// - well-known file names are matched case-insensitively;
/// - when several exist, `candidateNames` order decides (favicon first), and
///   a root icon always wins over a subfolder icon.
package enum ProjectIconDiscovery {

    package static let candidateNames: [String] = [
        "favicon.ico",
        "favicon.png",
        "apple-touch-icon.png",
        "favicon.webp",
        "favicon.jpg",
        "favicon.svg",
        "logo.png",
        "logo.svg",
        "logo.webp",
        "logo.jpg",
        "icon.png",
        "icon.svg",
        "icon.webp",
        "symbol.png",
        "symbol.svg",
        "mark.png",
        "mark.svg",
        "brand.png",
        "brand.svg",
        "app-logo.png",
        "app-icon.png",
        "AppIcon.icns",
    ]

    /// Standard project subfolders searched at depth 1 (never deeper).
    package static let allowedSubdirectories: [String] = [
        "assets",
        "public",
        "static",
        "Resources",
        "img",
        "images",
    ]

    /// The URL of the project's icon file, or nil when none is found.
    /// - Input: `projectPath` — String, `fileManager` — FileManager, `names` — [String], `subdirectories` — [String]
    /// - Output: URL?
    /// - What: The URL of the project's icon file, or nil when none is found.
    /// - Dependencies: `FileManager`, `ObjCBool`
    package static func iconURL(
        forProjectAt projectPath: String,
        fileManager: FileManager = .default,
        names: [String] = candidateNames,
        subdirectories: [String] = allowedSubdirectories
    ) -> URL? {
        guard !projectPath.isEmpty else { return nil }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: projectPath, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }

        let root = URL(fileURLWithPath: projectPath)
        var baseURLs = [root]
        for sub in subdirectories {
            let url = root.appendingPathComponent(sub)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                baseURLs.append(url)
            }
        }

        for base in baseURLs {
            if let url = firstMatch(in: base, fileManager: fileManager, names: names) {
                return url
            }
        }
        // Источники проекта не дали иконку — берём её из того, что проект
        // собирает: Xcode AppIcon, папки сборки, готовые .app (2026-11-28).
        if let url = xcodeAppIcon(in: root, fileManager: fileManager) { return url }
        let buildDirs = builtOutputDirectories.map { root.appendingPathComponent($0) }
            .filter { isDirectoryURL($0, fileManager) }
        for dir in buildDirs {
            if let url = firstMatch(in: dir, fileManager: fileManager, names: names) {
                return url
            }
        }
        for dir in [root] + buildDirs {
            if let url = appBundleIcon(in: dir, fileManager: fileManager) { return url }
        }
        return nil
    }

    /// Папки с результатом сборки, просматриваемые на глубину 1.
    package static let builtOutputDirectories: [String] = ["dist", "build", "out", "release"]

    /// Иконка Xcode-проекта: `<root>/*.xcassets` или `<root>/<dir>/*.xcassets`
    /// → `AppIcon.appiconset` → самая крупная PNG. Глубже двух уровней не ищем.
    /// - Input: `root` — URL, `fileManager` — FileManager
    /// - Output: URL?
    /// - What: Иконка Xcode-проекта: `<root>/*.xcassets` или `<root>/<dir>/*.xcassets` → `AppIcon.appiconset` → самая крупная PNG. Глубже двух уровней не ищем.
    /// - Dependencies: `FileManager`, `AppIcon.appiconset`
    package static func xcodeAppIcon(in root: URL, fileManager: FileManager = .default) -> URL? {
        var catalogs: [URL] = []
        let topLevel = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        for entry in topLevel.sorted() where !ignoredDirectories.contains(entry.lowercased()) {
            let url = root.appendingPathComponent(entry)
            if entry.lowercased().hasSuffix(".xcassets") {
                catalogs.append(url)
            } else if isDirectoryURL(url, fileManager), !entry.hasPrefix(".") {
                let nested = (try? fileManager.contentsOfDirectory(atPath: url.path)) ?? []
                catalogs += nested.sorted()
                    .filter { $0.lowercased().hasSuffix(".xcassets") }
                    .map { url.appendingPathComponent($0) }
            }
        }
        for catalog in catalogs {
            let set = catalog.appendingPathComponent("AppIcon.appiconset")
            guard let files = try? fileManager.contentsOfDirectory(atPath: set.path) else { continue }
            let largest = files
                .filter { $0.lowercased().hasSuffix(".png") }
                .map { set.appendingPathComponent($0) }
                .max { fileSize($0, fileManager) < fileSize($1, fileManager) }
            if let largest { return largest }
        }
        return nil
    }

    /// Иконка готового приложения `*.app` в папке: `CFBundleIconFile` из
    /// Info.plist, иначе первый `.icns` в `Contents/Resources`.
    /// - Input: `directory` — URL, `fileManager` — FileManager
    /// - Output: URL?
    /// - What: Иконка готового приложения `*.app` в папке: `CFBundleIconFile` из Info.plist, иначе первый `.icns` в `Contents/Resources`.
    /// - Dependencies: `FileManager`, `Contents`, `Resources`, `NSDictionary`, `Info.plist`, `CFBundleIconFile`
    package static func appBundleIcon(in directory: URL, fileManager: FileManager = .default) -> URL? {
        let entries = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        for bundle in entries.sorted() where bundle.lowercased().hasSuffix(".app") {
            let contents = directory.appendingPathComponent(bundle).appendingPathComponent("Contents")
            let resources = contents.appendingPathComponent("Resources")
            if let plist = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
               let name = plist["CFBundleIconFile"] as? String, !name.isEmpty {
                let file = name.lowercased().hasSuffix(".icns") ? name : name + ".icns"
                let url = resources.appendingPathComponent(file)
                if fileManager.fileExists(atPath: url.path) { return url }
            }
            let icns = ((try? fileManager.contentsOfDirectory(atPath: resources.path)) ?? [])
                .sorted().first { $0.lowercased().hasSuffix(".icns") }
            if let icns { return resources.appendingPathComponent(icns) }
        }
        return nil
    }

    /// Каталоги зависимостей и служебные папки — никогда не просматриваются.
    private static let ignoredDirectories: Set<String> = [
        "node_modules", "pods", "carthage", "vendor", ".build", "deriveddata", ".git"
    ]

    /// Проверяет, что по URL лежит каталог.
    ///
    /// - Input: `url` — путь; `fileManager` — файловый менеджер.
    /// - Output: true, если путь существует и это каталог.
    /// - What: использует `fileExists(atPath:isDirectory:)`.
    /// - Dependencies: `FileManager`.
    private static func isDirectoryURL(_ url: URL, _ fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Возвращает размер файла в байтах.
    ///
    /// - Input: `url` — файл; `fileManager`.
    /// - Output: размер или 0, если атрибуты недоступны.
    /// - What: читает `.size` из `attributesOfItem`.
    /// - Dependencies: `FileManager`.
    private static func fileSize(_ url: URL, _ fileManager: FileManager) -> Int {
        ((try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Ищет в каталоге первый файл из списка имён без учёта регистра.
    ///
    /// - Input: `base` — каталог; `fileManager`; `names` — имена по приоритету.
    /// - Output: URL файла с реальным регистром имени или nil.
    /// - What: строит словарь «нижний регистр → фактическое имя» (ФС может быть регистронезависимой), берёт первое имя из `names`, чей путь — файл, а не каталог.
    /// - Dependencies: `FileManager`.
    private static func firstMatch(
        in base: URL,
        fileManager: FileManager,
        names: [String]
    ) -> URL? {
        guard let entries = try? fileManager.contentsOfDirectory(atPath: base.path) else {
            return nil
        }
        // Lowercased name → actual on-disk name (the filesystem may be
        // case-insensitive, and we must return the real file name).
        var entriesByLowercasedName: [String: String] = [:]
        for entry in entries {
            entriesByLowercasedName[entry.lowercased()] = entry
        }

        for name in names {
            guard let actualName = entriesByLowercasedName[name.lowercased()] else { continue }
            let url = base.appendingPathComponent(actualName)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                return url
            }
        }
        return nil
    }
}
