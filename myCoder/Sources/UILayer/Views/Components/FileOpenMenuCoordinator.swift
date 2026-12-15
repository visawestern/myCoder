import SwiftUI
import AppKit
import Quartz
import UniformTypeIdentifiers

package final class FileOpenMenuCoordinator: NSObject, QLPreviewPanelDataSource {
    /// DI-шов для тестов: перехватывает меню вместо `NSMenu.popUp`.
    /// Дефолт nil сохраняет прод-поведение (меню открывается в точке экрана).
    package var menuPresenter: ((NSMenu, NSPoint) -> Void)?
    /// DI-шов для тестов: заменяет системный опрос приложений (LaunchServices),
    /// который в headless-контексте блокирует главный поток. Дефолт nil —
    /// реальные `ChatFileOpenLogic.defaultApplication/applicationsThatCanOpen`.
    package var applicationCandidates: ((URL) -> (default: URL?, others: [URL]))?
    /// Per-instance localization keeps menu construction independent of the
    /// process-wide language while preserving the production default.
    package var localize: (String) -> String = { L.t($0) }
    /// Корень проекта для пункта «Копировать относительный путь».
    package var projectRoot: String?
    /// Файл для Quick Look (источник данных панели предпросмотра).
    private var previewURL: URL?

    /// Builds and shows the file action menu for a path.
    ///
    /// - Input: absolute path and the already converted screen point.
    /// - Output: none; the menu is delivered through `menuPresenter` or `popUp`.
    /// - What: files get an "Open With" submenu (default app, internal
    ///   browser for previewable types, deduped alternatives, Choose App),
    ///   Reveal, containing folder, Quick Look, Terminal and copy actions;
    ///   directories get Finder/Terminal/copy actions.
    /// - Dependencies: `ChatFileOpenLogic`, `L`, `FileManager`, `NSMenu`, `Quartz`.
    package func presentOpenWithMenu(for rawPath: String, at screenPoint: NSPoint) {
        // S11: ссылка своей схемы или file:// — в обычный путь, иначе
        // Quick Look, Finder и «Открыть с помощью» получали чужой адрес.
        let absolutePath = ChatFileLinkLogic.plainFilePath(rawPath)
        MyCoderAPIServer.appendLog("🧭 fileMenu present: \(absolutePath) at \(screenPoint)")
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
            let terminal = NSMenuItem(
                title: localize("Open in Terminal"),
                action: #selector(openInTerminal(_:)),
                keyEquivalent: ""
            )
            terminal.target = self
            terminal.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
            menu.addItem(terminal)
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

        // Подменю «Открыть с помощью»: дефолт, внутренний браузер (для
        // предпросматриваемых типов), дедуплицированные альтернативы и
        // явный выбор приложения — плоский список из восьми приложений
        // с дублями (Chromium ×4) больше не нужен.
        let openWithMenu = NSMenu()
        let defaultItem = NSMenuItem(
            title: localize("Open with") + " — " + (defaultApp.map { ChatFileOpenLogic.applicationName(at: $0) } ?? localize("Default application")),
            action: #selector(openWithDefault(_:)),
            keyEquivalent: ""
        )
        defaultItem.target = self
        defaultItem.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: defaultApp)
        openWithMenu.addItem(defaultItem)

        if ChatFileOpenLogic.isPreviewableInBrowser(fileURL) {
            let browserItem = NSMenuItem(
                title: localize("Open in Internal Browser"),
                action: #selector(openInInternalBrowser(_:)),
                keyEquivalent: ""
            )
            browserItem.target = self
            browserItem.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
            openWithMenu.addItem(browserItem)
        }

        for appURL in dedupedApps(ordered.filter { $0 != defaultApp }).prefix(8) {
            let item = NSMenuItem(
                title: ChatFileOpenLogic.applicationName(at: appURL),
                action: #selector(openWithApp(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: appURL)
            openWithMenu.addItem(item)
        }

        openWithMenu.addItem(.separator())
        let chooseItem = NSMenuItem(
            title: localize("Choose App…"),
            action: #selector(chooseApp(_:)),
            keyEquivalent: ""
        )
        chooseItem.target = self
        chooseItem.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
        openWithMenu.addItem(chooseItem)

        let menu = NSMenu()
        let openWithItem = NSMenuItem(title: localize("Open With"), action: nil, keyEquivalent: "")
        openWithItem.submenu = openWithMenu
        menu.addItem(openWithItem)

        let finderItem = NSMenuItem(
            title: localize("Reveal in Finder"),
            action: #selector(revealInFinder(_:)),
            keyEquivalent: ""
        )
        finderItem.target = self
        finderItem.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
        menu.addItem(finderItem)

        let folderItem = NSMenuItem(
            title: localize("Open Containing Folder"),
            action: #selector(openContainingFolder(_:)),
            keyEquivalent: ""
        )
        folderItem.target = self
        folderItem.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
        menu.addItem(folderItem)

        let quickLookItem = NSMenuItem(
            title: localize("Quick Look"),
            action: #selector(quickLook(_:)),
            keyEquivalent: ""
        )
        quickLookItem.target = self
        quickLookItem.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
        menu.addItem(quickLookItem)

        let terminalItem = NSMenuItem(
            title: localize("Open in Terminal"),
            action: #selector(openInTerminal(_:)),
            keyEquivalent: ""
        )
        terminalItem.target = self
        terminalItem.representedObject = FileOpenTarget(
            fileURL: fileURL.deletingLastPathComponent(), applicationURL: nil)
        menu.addItem(terminalItem)

        addCopyItems(to: menu, fileURL: fileURL)

        present(menu, at: screenPoint)
    }

    /// Дедупликация приложений по bundle id (LaunchServices отдаёт
    /// несколько копий одного приложения разными путями).
    ///
    /// - Input: URL приложений.
    /// - Output: первые вхождения каждого bundle id, порядок сохранён.
    /// - What: ключ — bundleIdentifier, иначе путь.
    /// - Dependencies: нет.
    private func dedupedApps(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            let key = Bundle(url: url)?.bundleIdentifier ?? url.path
            if seen.insert(key).inserted {
                result.append(url)
            }
        }
        return result
    }

    /// Пункты копирования пути в меню файла.
    ///
    /// - Input: меню и URL файла.
    /// - Output: none; добавляет разделитель и пункты копирования.
    /// - What: имя, полный путь и (если файл внутри проекта) путь от корня.
    /// - Dependencies: `localize`, `FileOpenTarget`, `ChatFileOpenLogic`.
    private func addCopyItems(to menu: NSMenu, fileURL: URL) {
        menu.addItem(.separator())
        let copyName = NSMenuItem(
            title: localize("Copy Name"),
            action: #selector(copyName(_:)),
            keyEquivalent: ""
        )
        copyName.target = self
        copyName.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
        menu.addItem(copyName)
        let copyPath = NSMenuItem(
            title: localize("Copy Path"),
            action: #selector(copyPath(_:)),
            keyEquivalent: ""
        )
        copyPath.target = self
        copyPath.representedObject = FileOpenTarget(fileURL: fileURL, applicationURL: nil)
        menu.addItem(copyPath)
        if let relative = ChatFileOpenLogic.relativePath(of: fileURL.path, from: projectRoot) {
            let copyRelative = NSMenuItem(
                title: localize("Copy Relative Path"),
                action: #selector(copyRelativePath(_:)),
                keyEquivalent: ""
            )
            copyRelative.target = self
            copyRelative.representedObject = FileOpenTarget(
                fileURL: fileURL, applicationURL: nil, relativePath: relative)
            menu.addItem(copyRelative)
        }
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

    /// Открывает содержащую папку файла в Finder.
    ///
    /// - Input: пункт меню с `FileOpenTarget`.
    /// - Output: none.
    /// - What: открывает родительский каталог файла.
    /// - Dependencies: `ChatFileOpenLogic`.
    @objc private func openContainingFolder(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget else { return }
        ChatFileOpenLogic.open(fileURL: target.fileURL.deletingLastPathComponent(), applicationURL: nil)
    }

    /// Открывает каталог в Terminal.
    ///
    /// - Input: пункт меню с `FileOpenTarget` (целевой каталог).
    /// - Output: none.
    /// - What: делегирует `ChatFileOpenLogic.openTerminal`.
    /// - Dependencies: `ChatFileOpenLogic`.
    @objc private func openInTerminal(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget else { return }
        ChatFileOpenLogic.openTerminal(at: target.fileURL)
    }

    /// Предпросмотр файла через Quick Look.
    ///
    /// - Input: пункт меню с `FileOpenTarget`.
    /// - Output: none.
    /// - What: `QLPreviewPanel` с одним элементом — этот файл.
    /// - Dependencies: `Quartz` (QLPreviewPanel).
    @objc private func quickLook(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget,
              let panel = QLPreviewPanel.shared() else { return }
        previewURL = URL(fileURLWithPath: ChatFileLinkLogic.plainFilePath(target.fileURL.path))
        panel.dataSource = self
        panel.currentPreviewItemIndex = 0
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
        // S11: при показе панель ищет контроллер по цепочке респондеров и
        // находила текстовое поле чата — оно подменяло источник данных
        // своей ссылкой `mycoder-file:` (иконка «интернет-адрес» вместо
        // файла). Источник ставится снова после смены контроллера.
        DispatchQueue.main.async { [weak self] in
            guard let self, panel.isVisible else { return }
            panel.dataSource = self
            panel.reloadData()
        }
    }

    /// true, пока есть файл для Quick Look (S11).
    package var hasPreviewItem: Bool { previewURL != nil }

    /// Подключить панель Quick Look к этому источнику (S11).
    ///
    /// - Input: панель предпросмотра.
    /// - Output: нет.
    /// - What: текстовое поле чата отдаёт управление панелью координатору,
    ///   а не показывает свою ссылку.
    /// - Dependencies: `QLPreviewPanel`.
    package func attachPreviewPanel(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.reloadData()
    }

    /// Открывает файл во внутреннем браузере приложения.
    ///
    /// - Input: пункт меню с `FileOpenTarget`.
    /// - Output: none.
    /// - What: постит уведомление; панель браузера поднимает ChatPanelView.
    /// - Dependencies: `NotificationCenter`.
    @objc private func openInInternalBrowser(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget else { return }
        NotificationCenter.default.post(
            name: Notification.Name("openFileInInternalBrowser"),
            object: nil,
            userInfo: ["path": target.fileURL.path])
    }

    /// Явный выбор приложения для открытия файла.
    ///
    /// - Input: пункт меню с `FileOpenTarget`.
    /// - Output: none.
    /// - What: `NSOpenPanel` выбора .app, затем открытие выбранным приложением.
    /// - Dependencies: `NSOpenPanel`, `ChatFileOpenLogic`.
    @objc private func chooseApp(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        Task { @MainActor in
            guard await SheetModalSupport.panel(panel) == .OK, let appURL = panel.url else { return }
            ChatFileOpenLogic.open(fileURL: target.fileURL, applicationURL: appURL)
        }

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

    /// Копирует путь файла относительно корня проекта.
    ///
    /// - Input: пункт меню с `FileOpenTarget` (relativePath задан при сборке меню).
    /// - Output: none.
    /// - What: относительный путь — в `NSPasteboard`.
    /// - Dependencies: `NSPasteboard`.
    @objc private func copyRelativePath(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? FileOpenTarget,
              let relative = target.relativePath else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(relative, forType: .string)
    }

    // MARK: - QLPreviewPanelDataSource

    /// Число элементов предпросмотра: один файл или пусто.
    ///
    /// - Input: панель предпросмотра.
    /// - Output: 1 при заданном previewURL, иначе 0.
    /// - What: источник данных Quick Look для одного файла.
    /// - Dependencies: none.
    package func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURL == nil ? 0 : 1
    }

    /// Элемент предпросмотра по индексу.
    ///
    /// - Input: панель и индекс элемента.
    /// - Output: URL файла как QLPreviewItem (или nil).
    /// - What: отдаёт сохранённый previewURL.
    /// - Dependencies: none.
    package func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        previewURL as NSURL?
    }
}

package final class FileOpenTarget: NSObject {
    package let fileURL: URL
    package let applicationURL: URL?
    /// Путь от корня проекта для «Копировать относительный путь».
    package let relativePath: String?

    package init(fileURL: URL, applicationURL: URL?, relativePath: String? = nil) {
        self.fileURL = fileURL
        self.applicationURL = applicationURL
        self.relativePath = relativePath
    }
}

