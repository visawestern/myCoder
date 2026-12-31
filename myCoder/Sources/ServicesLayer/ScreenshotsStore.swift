import AppKit
import Foundation

import MyCoderCore
import MyCoderStorage
/// The app's own screenshots: captured from the window's view tree
/// (`AppWindowCapture`) and saved into `~/myCoderScreenshots`.
///
/// This is the single code path shared by BOTH the «Скриншоты» menu item and
/// the HTTP action `ui.screenshot` — there is no API-only capture that a user
/// could not also do from the interface.
@MainActor
package struct ScreenshotsStore {
    package struct ShotInfo: Codable, Equatable, Sendable {
        package var path: String
        package var width: Int
        package var height: Int
        package var method: String
        package var windowTitle: String
        package var bytes: Int

        package var dictionary: [String: Any] {
            [
                "path": path,
                "width": width,
                "height": height,
                "method": method,
                "windowTitle": windowTitle,
                "bytes": bytes
            ]
        }
    }

    package enum Error: LocalizedError {
        case captureFailed

        package var errorDescription: String? {
            switch self {
            case .captureFailed: return "No visible window content to capture"
            }
        }
    }

    /// - Input: `homeDirectory`.
    /// - Output: каталог скриншотов `~/myCoderScreenshots`.
    /// - What: собирает путь от домашнего каталога.
    /// - Dependencies: `FileManager`.
    package static func directory(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory.appendingPathComponent("myCoderScreenshots", isDirectory: true)
    }

    /// Capture the front app window and save it into the screenshots folder.
    /// Returns the saved shot's metadata.
    @discardableResult
    /// - Input: `homeDirectory` — URL
    /// - Output: ShotInfo
    /// - What: Capture the front app window and save it into the screenshots folder. Returns the saved shot's metadata.
    /// - Dependencies: `FileManager.default`, `ShotInfo`, `AppWindowCapture.capture`, `AppWindowCapture.write`
    package static func captureAndSave(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> ShotInfo {
        try captureAndSave(homeDirectory: homeDirectory, capture: { AppWindowCapture.capture() })
    }

    /// Saves a shot from an explicitly scoped capture operation.
    ///
    /// - Input: destination home and a synchronous capture operation.
    /// - Output: persisted PNG metadata, or captureFailed without creating a folder.
    /// - What: shares the production write/list contract without selecting a different window.
    /// - Dependencies: AppWindowCapture.Shot, FileManager, AppWindowCapture.write.
    package static func captureAndSave(homeDirectory: URL, capture: () -> AppWindowCapture.Shot?) throws -> ShotInfo {
        guard let shot = capture() else {
            throw Error.captureFailed
        }
        let dir = directory(homeDirectory: homeDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = isoStamp()
        let url = dir.appendingPathComponent("shot-\(stamp).png")
        try AppWindowCapture.write(shot, to: url)
        return ShotInfo(
            path: canonicalPath(of: url),
            width: shot.width,
            height: shot.height,
            method: shot.method,
            windowTitle: shot.windowTitle,
            bytes: shot.pngData.count
        )
    }

    /// The saved screenshots, newest first.
    /// - Input: `homeDirectory` — URL
    /// - Output: [ShotInfo]
    /// - What: The saved screenshots, newest first.
    /// - Dependencies: `FileManager.default`, `ShotInfo`
    package static func list(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [ShotInfo] {
        let dir = directory(homeDirectory: homeDirectory)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else { return [] }
        return urls
            .filter { $0.pathExtension.lowercased() == "png" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .compactMap { url in
                guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else {
                    return nil
                }
                let stamp = values.contentModificationDate.map { isoStamp(from: $0) } ?? ""
                return ShotInfo(
                    path: url.path,
                    width: 0,
                    height: 0,
                    method: "saved",
                    windowTitle: stamp,
                    bytes: values.fileSize ?? 0
                )
            }
    }

    /// Open the screenshots folder in Finder.
    ///
    /// `open` is injectable so tests can verify the directory is created and
    /// the right URL is opened without launching Finder.
    /// - Input: `homeDirectory` — URL, `open` — (URL) -> Void
    /// - Output: нет
    /// - What: Open the screenshots folder in Finder.
    /// - Dependencies: `FileManager.default`, `ChatFileOpenLogic.openFolder`
    package static func reveal(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        open: (URL) -> Void = { ChatFileOpenLogic.openFolder($0) }
    ) {
        let dir = directory(homeDirectory: homeDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        open(dir)
    }

    /// - Input: `date`.
    /// - Output: ISO8601-метка с `:` заменёнными на `-`.
    /// - What: безопасное для имени файла время.
    /// - Dependencies: `ISO8601DateFormatter`.
    private static func isoStamp(from date: Date = Date()) -> String {
        ISO8601DateFormatter().string(from: date).replacingOccurrences(of: ":", with: "-")
    }

    /// Канонический путь файла в ТОМ ЖЕ виде, что отдаёт `list`:
    /// `contentsOfDirectory` резолвит симлинки (/var → /private/var на
    /// macOS), а `URL.resolvingSymlinksInPath()` — нет (квинк Foundation,
    /// проверено 2026-11-19). Без этого captureAndSave возвращал строку,
    /// не совпадающую с путём того же файла из `list`.
    /// - Input: `url` — URL
    /// - Output: String
    /// - What: Канонический путь файла в ТОМ ЖЕ виде, что отдаёт `list`: `contentsOfDirectory` резолвит симлинки (/var → /private/var на macOS), а `URL.resolvingSymlinksInPath()` — нет (квинк Foundation, проверено 2026-11-19). Без этого captureAndSave возвращал строку, не совпадающую с путём того же файла из `list`.
    /// - Dependencies: `FileManager.default`
    private static func canonicalPath(of url: URL) -> String {
        let parent = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        if let match = try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: nil
        ).first(where: { $0.lastPathComponent == name }) {
            return match.path
        }
        return url.path
    }
}
