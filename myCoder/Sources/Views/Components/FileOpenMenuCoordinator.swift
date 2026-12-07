import SwiftUI
import AppKit

final class FileOpenMenuCoordinator: NSObject {
    /// DI-шов для тестов: перехватывает меню вместо `NSMenu.popUp`.
    /// Дефолт nil сохраняет прод-поведение (меню открывается в точке экрана).
    var menuPresenter: ((NSMenu, NSPoint) -> Void)?
    /// DI-шов для тестов: заменяет системный опрос приложений (LaunchServices),
    /// который в headless-контексте блокирует главный поток. Дефолт nil —
    /// реальные `ChatFileOpenLogic.defaultApplication/applicationsThatCanOpen`.
    var applicationCandidates: ((URL) -> (default: URL?, others: [URL]))?
    /// Per-instance localization keeps menu construction independent of the
    /// process-wide language while preserving the production default.
    var localize: (String) -> String = { L.t($0) }

    /// Builds and shows the "Open with / Reveal in Finder" menu for a path.
    ///
    /// - Input: absolute path and the already converted screen point.
    /// - Output: none; the menu is delivered through `menuPresenter` or `popUp`.
    /// - What: for directories offers Finder + Reveal, for files the default
    ///   app, up to eight alternatives and Reveal, all targeting this coordinator.
    /// - Dependencies: `ChatFileOpenLogic`, `L`, `FileManager`, `NSMenu`.
    func presentOpenWithMenu(for absolutePath: String, at screenPoint: NSPoint) {
        let fileURL = URL(fileURLWithPath: absolutePath)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: absolutePath, isDirectory: &isDirectory)

        if exists, isDirectory.boolValue {
            // Папка: открыть её в Finder (или в приложении по умолчанию).
            let menu = NSMenu()
            let openInFinder = NSMenuItem(
                title: localize("Open in Finder"),
                action: #selector(openInFinder(_:)),
                keyEquivalent: ""
            )
            openInFinder.target = self
            openInFinder.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
            menu.addItem(openInFinder)
            let reveal = NSMenuItem(
                title: localize("Reveal in Finder"),
                action: #selector(revealInFinder(_:)),
                keyEquivalent: ""
            )
            reveal.target = self
            reveal.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
            menu.addItem(reveal)
            addCopyItems(to: menu, fileURL: fileURL)
            present(menu, at: screenPoint)
            return
        }

        let defaultApp: URL?
        let others: [URL]
        if let applicationCandidates {
            (defaultApp, others) = applicationCandidates(fileURL)
        } else {
            defaultApp = ChatFileOpenLogic.defaultApplication(fileURL: fileURL)
            others = ChatFileOpenLogic.applicationsThatCanOpen(fileURL: fileURL)
        }
        let ordered = ChatFileOpenLogic.orderedApplications(default: defaultApp, candidates: others)

        let menu = NSMenu()
        let defaultItem = NSMenuItem(
            title: localize("Open with") + " — " + (defaultApp.map { ChatFileOpenLogic.applicationName(at: $0) } ?? localize("Default application")),
            action: #selector(openWithDefault(_:)),
            keyEquivalent: ""
        )
        defaultItem.target = self
        defaultItem.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: defaultApp)
        menu.addItem(defaultItem)

        for appURL in ordered.dropFirst().prefix(8) {
            let item = NSMenuItem(
                title: ChatFileOpenLogic.applicationName(at: appURL),
                action: #selector(openWithApp(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: appURL)
            menu.addItem(item)
        }

        if !ordered.dropFirst().isEmpty {
            menu.addItem(.separator())
        }
        let finderItem = NSMenuItem(
            title: localize("Reveal in Finder"),
            action: #selector(revealInFinder(_:)),
            keyEquivalent: ""
        )
        finderItem.target = self
        finderItem.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
        menu.addItem(finderItem)
        addCopyItems(to: menu, fileURL: fileURL)

        present(menu, at: screenPoint)
    }

    /// Пункты копирования пути в меню файла.
    ///
    /// - Input: меню и URL файла.
    /// - Output: none; добавляет разделитель и два пункта копирования.
    /// - What: полный путь и только имя файла — в буфер обмена.
    /// - Dependencies: `localize`, `FileOpenTarget`.
    private func addCopyItems(to menu: NSMenu, fileURL: URL) {
        menu.addItem(.separator())
        let copyPath = NSMenuItem(
            title: localize("Copy Path"),
            action: #selector(copyPath(_:)),
            keyEquivalent: ""
        )
        copyPath.target = self
        copyPath.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
        menu.addItem(copyPath)
        let copyName = NSMenuItem(
            title: localize("Copy Name"),
            action: #selector(copyName(_:)),
            keyEquivalent: ""
        )
        copyName.target = self
        copyName.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
        menu.addItem(copyName)
    }

        /// Копирует полный путь файла в буфер обмена.
    ///
    /// - Input: пункт меню с `FileOpenTarget`.
    /// - Output: none.
    /// - What: абсолютный путь — в `NSPasteboard`.
    /// - Dependencies: `NSPasteboard`.
@objc private func copyPath(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(target.fileURL.path, forType: .string)
    }

        /// Копирует только имя файла в буфер обмена.
    ///
    /// - Input: пункт меню с `FileOpenTarget`.
    /// - Output: none.
    /// - What: `lastPathComponent` — в `NSPasteboard`.
    /// - Dependencies: `NSPasteboard`.
@objc private func copyName(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(target.fileURL.lastPathComponent, forType: .string)
    }

    /// Delivers a built menu at the requested screen point.
    ///
    /// - Input: menu and screen point.
    /// - Output: none.
    /// - What: calls the injected presenter in tests, otherwise pops the menu up.
    /// - Dependencies: `NSMenu.popUp` (production default only).
    private func present(_ menu: NSMenu, at screenPoint: NSPoint) {
        if let menuPresenter {
            menuPresenter(menu, screenPoint)
        } else {
            menu.popUp(positioning: nil, at: screenPoint, in: nil)
        }
    }

        /// Открывает папку в Finder.
    ///
    /// - Input: пункт меню с `FileOpenTarget`.
    /// - Output: none.
    /// - What: делегирует `ChatFileOpenLogic.open` без приложения.
    /// - Dependencies: `ChatFileOpenLogic`.
@objc private func openInFinder(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget else { return }
        ChatFileOpenLogic.open(fileURL: target.fileURL, applicationURL: nil)
    }

        /// Открывает файл приложением по умолчанию из пункта меню.
    ///
    /// - Input: пункт меню с `FileOpenTarget`.
    /// - Output: none.
    /// - What: делегирует `ChatFileOpenLogic.open`.
    /// - Dependencies: `ChatFileOpenLogic`.
@objc private func openWithDefault(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget else { return }
        ChatFileOpenLogic.open(fileURL: target.fileURL, applicationURL: target.applicationURL)
    }

        /// Открывает файл выбранным приложением из пункта меню.
    ///
    /// - Input: пункт меню с `FileOpenTarget`.
    /// - Output: none.
    /// - What: делегирует `ChatFileOpenLogic.open` с приложением из пункта.
    /// - Dependencies: `ChatFileOpenLogic`.
@objc private func openWithApp(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget else { return }
        ChatFileOpenLogic.open(fileURL: target.fileURL, applicationURL: target.applicationURL)
    }

        /// Показывает файл в Finder.
    ///
    /// - Input: пункт меню с `FileOpenTarget`.
    /// - Output: none.
    /// - What: делегирует `ChatFileOpenLogic.revealInFinder`.
    /// - Dependencies: `ChatFileOpenLogic`.
@objc private func revealInFinder(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget else { return }
        ChatFileOpenLogic.revealInFinder(fileURL: target.fileURL)
    }
}

final class FileOpenTarget: NSObject {
    let fileURL: URL
    let applicationURL: URL?

    init(fileURL: URL, applicationURL: URL?) {
        self.fileURL = fileURL
        self.applicationURL = applicationURL
    }
}

extension NSAttributedString.Key {
    static let chatFilePath = NSAttributedString.Key("com.mycoder.chatFilePath")
}
