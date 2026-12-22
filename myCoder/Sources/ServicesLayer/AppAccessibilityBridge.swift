import AppKit
import ApplicationServices

import MyCoderCore
import MyCoderStorage
/// In-process accessibility bridge. It exposes the same tree VoiceOver sees, so
/// automation can press any button/menu item without hard-coded screen
/// coordinates. If macOS has not trusted the app for Accessibility, the tree is
/// empty and the error names the exact System Settings pane.
@MainActor
package struct AppAccessibilityBridge {
    /// Дерево доступности как данные. Тип живёт в `AppAccessibilityMatcher`,
    /// чтобы правила выбора элемента были чистыми и покрытыми без AX:
    /// мост только наполняет и использует их.
    package typealias Entry = AppAccessibilityMatcher.Entry

    // Production and test instances never share mutable dependencies. The
    // router keeps this immutable instance for requests from the existing API.
    package static let system = AppAccessibilityBridge(
        activateApplication: {
            // The SwiftPM runner can have no NSApplication instance.
            NSApp?.activate()
            NSRunningApplication.current.activate(options: [.activateAllWindows])
        },
        isTrusted: { AXIsProcessTrusted() },
        keyWindowProvider: { AppAccessibilityBridge.systemKeyWindow() },
        applicationElementProvider: { AXUIElementCreateApplication(getpid()) },
        performAction: { element, action in
            AXUIElementPerformAction(element, action as CFString)
        },
        setAttributeValue: { element, attribute, value in
            AXUIElementSetAttributeValue(element, attribute as CFString, value as CFTypeRef)
        },
        attributeReader: { element, attribute in
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
            return value
        }
    )

    private let activateApplication: () -> Void
    private let isTrusted: () -> Bool
    private let keyWindowProvider: () -> AXUIElement?
    private let applicationElementProvider: () -> AXUIElement?
    private let performAction: (AXUIElement, String) -> AXError
    private let setAttributeValue: (AXUIElement, String, Any) -> AXError
    private let attributeReader: (AXUIElement, String) -> Any?

    /// Creates an isolated bridge. Omitted callbacks do not access macOS AX.
    package init(
        activateApplication: @escaping () -> Void,
        isTrusted: @escaping () -> Bool,
        keyWindowProvider: @escaping () -> AXUIElement? = { nil },
        applicationElementProvider: @escaping () -> AXUIElement? = { nil },
        performAction: @escaping (AXUIElement, String) -> AXError = { _, _ in .failure },
        setAttributeValue: @escaping (AXUIElement, String, Any) -> AXError = { _, _, _ in .failure },
        attributeReader: @escaping (AXUIElement, String) -> Any? = { _, _ in nil }
    ) {
        self.activateApplication = activateApplication
        self.isTrusted = isTrusted
        self.keyWindowProvider = keyWindowProvider
        self.applicationElementProvider = applicationElementProvider
        self.performAction = performAction
        self.setAttributeValue = setAttributeValue
        self.attributeReader = attributeReader
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: активирует приложение и его окна через зависимость моста.
    /// - Dependencies: `activateApplication`.
    package func activate() {
        activateApplication()
    }

    /// - Input: `maxDepth` — глубина обхода; `limit` — максимум узлов.
    /// - Output: словарь дерева (или честный отказ без AX-разрешения/окна).
    /// - What: активирует приложение, обходит AX-дерево ключевого окна и
    ///   собирает строки с кадрами элементов для REST-клиента.
    /// - Dependencies: `AppAccessibilityBridgeData`, `attributeReader`.
    package func tree(maxDepth: Int, limit: Int) -> [String: Any] {
        activate()
        guard isTrusted() else {
            return AppAccessibilityBridgeData.treeUntrustedPayload()
        }
        guard let window = keyWindowProvider() else {
            return AppAccessibilityBridgeData.treeNoWindowPayload()
        }
        var entries: [Entry] = []
        collect(window, path: "0", depth: 0, maxDepth: maxDepth, limit: limit, into: &entries)
        return AppAccessibilityBridgeData.treePayload(
            appName: NSRunningApplication.current.localizedName ?? "myCoder",
            windowTitle: stringAttribute(window, kAXTitleAttribute) ?? "",
            entries: entries
        )
    }

    /// - Input: параметры клика.
    /// - Output: результат действия.
    /// - What: активирует приложение, требует permission и кликает элемент.
    /// - Dependencies: `activate`, `isTrusted`, `AppActionError`.
    package func click(params: [String: Any]) throws -> [String: Any] {
        activate()
        guard isTrusted() else {
            throw AppActionError.failed("Accessibility permission is not granted to myCoder")
        }
        guard let window = keyWindowProvider() else {
            throw AppActionError.failed("No key window")
        }
        var entries: [Entry] = []
        collect(window, path: "0", depth: 0, maxDepth: 12, limit: 2000, into: &entries)
        guard let target = match(params: params, entries: entries, window: window) else {
            throw AppActionError.notFound("accessibility element")
        }
        let result = performAction(target.element, kAXPressAction)
        guard result == .success else {
            throw AppActionError.failed("AXPress failed (\(result.rawValue)) for \(target.role) \(target.title)")
        }
        return AppAccessibilityBridgeData.clickPayload(target)
    }

    /// - Input: параметры со value.
    /// - Output: результат действия.
    /// - What: активирует приложение и ставит значение элементу.
    /// - Dependencies: `activate`, `AppActionError`.
    package func setValue(params: [String: Any]) throws -> [String: Any] {
        guard let value = params["value"] as? String else {
            throw AppActionError.missingParameter("value")
        }
        activate()
        guard isTrusted() else {
            throw AppActionError.failed("Accessibility permission is not granted to myCoder")
        }
        guard let window = keyWindowProvider() else {
            throw AppActionError.failed("No key window")
        }
        var entries: [Entry] = []
        collect(window, path: "0", depth: 0, maxDepth: 12, limit: 2000, into: &entries)
        guard let target = match(params: params, entries: entries, window: window) else {
            throw AppActionError.notFound("accessibility element")
        }
        let result = setAttributeValue(target.element, kAXValueAttribute, value)
        guard result == .success else {
            throw AppActionError.failed("AXValue set failed (\(result.rawValue)) for \(target.role) \(target.title)")
        }
        return AppAccessibilityBridgeData.setValuePayload(target, value: value)
    }

    /// - Input: нет.
    /// - Output: пункты открытых меню приложения (title/identifier/index/frame).
    /// - What: обходит AX-дерево ПРИЛОЖЕНИЯ (не окна): контекстное меню после
    ///   правого клика и выпадающие меню находятся именно там.
    /// - Dependencies: `applicationElementProvider`, `AppAccessibilityMenuLogic`.
    package func menu() throws -> [String: Any] {
        activate()
        guard isTrusted() else {
            throw AppActionError.failed("Accessibility permission is not granted to myCoder")
        }
        let entries = try applicationEntries()
        return AppAccessibilityBridgeData.menuPayload(
            items: AppAccessibilityMenuLogic.visibleItems(in: entries)
        )
    }

    /// - Input: `title` / `identifier` / `index` пункта открытого меню.
    /// - Output: payload нажатия (status pressed).
    /// - What: находит пункт среди открытых меню и жмёт его через AXPress —
    ///   это и есть выбор действия из контекстного меню.
    /// - Dependencies: `AppAccessibilityMenuLogic`, `performAction`.
    package func menuClick(params: [String: Any]) throws -> [String: Any] {
        activate()
        guard isTrusted() else {
            throw AppActionError.failed("Accessibility permission is not granted to myCoder")
        }
        let entries = try applicationEntries()
        let items = AppAccessibilityMenuLogic.visibleItems(in: entries)
        guard let target = AppAccessibilityMenuLogic.match(params: params, items: items) else {
            throw AppActionError.notFound("menu item")
        }
        guard target.enabled else {
            throw AppActionError.failed("Menu item is disabled: \(target.title)")
        }
        let result = performAction(target.element, kAXPressAction)
        guard result == .success else {
            throw AppActionError.failed("AXPress failed (\(result.rawValue)) for menu item \(target.title)")
        }
        return AppAccessibilityBridgeData.clickPayload(target)
    }

    /// Элементы AX-дерева приложения целиком (меню + окна + открытые меню).
    /// Лимиты выше, чем у окна: пункты меню лежат глубоко под AXMenuBar.
    ///
    /// - Input: нет.
    /// - Output: плоский список Entry обхода приложения.
    /// - What: берёт корень приложения через DI-шов и обходит до 4000 узлов.
    /// - Dependencies: `applicationElementProvider`, `collect`.
    private func applicationEntries() throws -> [Entry] {
        guard let app = applicationElementProvider() else {
            throw AppActionError.failed("No application accessibility element")
        }
        var entries: [Entry] = []
        collect(app, path: "0", depth: 0, maxDepth: 14, limit: 4000, into: &entries)
        return entries
    }

    // MARK: - Tree

    /// Первое окно приложения как AX-элемент. В headless (SwiftPM-процесс)
    /// копировать окна неоткуда — возвращается nil.
    /// - Input: нет
    /// - Output: AXUIElement?
    /// - What: Первое окно приложения как AX-элемент. В headless (SwiftPM-процесс) копировать окна неоткуда — возвращается nil.
    /// - Dependencies: `AXUIElement`, `AXUIElementCreateApplication`, `CFTypeRef`, `AXUIElementCopyAttributeValue`, `CFString`
    private static func systemKeyWindow() -> AXUIElement? {
        let app = AXUIElementCreateApplication(getpid())
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement],
              let window = windows.first else { return nil }
        return window
    }

    /// - Input: AX-элемент, путь, глубина, лимиты.
    /// - Output: записи дерева accessibility.
    /// - What: рекурсивно обходит элементы с ограничениями.
    /// - Dependencies: `attributeReader`, `Entry`.
    private func collect(_ element: AXUIElement,
                         path: String,
                         depth: Int,
                         maxDepth: Int,
                         limit: Int,
                         into entries: inout [Entry]) {
        guard entries.count < limit else { return }
        let role = stringAttribute(element, kAXRoleAttribute) ?? ""
        let title = stringAttribute(element, kAXTitleAttribute) ?? ""
        let description = stringAttribute(element, kAXDescriptionAttribute) ?? ""
        let help = stringAttribute(element, kAXHelpAttribute) ?? ""
        let identifier = stringAttribute(element, kAXIdentifierAttribute) ?? ""
        let value = stringAttribute(element, kAXValueAttribute) ?? ""
        let enabled = boolAttribute(element, kAXEnabledAttribute) ?? true
        let children = childElements(element)
        entries.append(Entry(
            element: element,
            path: path,
            index: entries.count,
            role: role,
            title: title,
            description: description.isEmpty ? help : description,
            identifier: identifier,
            value: value,
            enabled: enabled,
            children: children.count,
            frame: frame(of: element)
        ))
        guard depth < maxDepth else { return }
        for (offset, child) in children.enumerated() {
            guard entries.count < limit else { return }
            collect(child,
                    path: "\(path).\(offset)",
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    limit: limit,
                    into: &entries)
        }
    }

    /// - Input: параметры, записи, окно.
    /// - Output: найденная запись или nil.
    /// - What: сначала ищет по path, затем по остальным критериям.
    /// - Dependencies: `resolve`, `Entry`.
    private func match(params: [String: Any],
                       entries: [Entry],
                       window: AXUIElement) -> Entry? {
        if let rawPath = params["path"] as? String, !rawPath.isEmpty {
            return resolve(path: rawPath, window: window)
        }
        // Остальные ключи — чистый выбор над данными (покрыт без AX).
        return AppAccessibilityMatcher.match(params: params, entries: entries)
    }

    /// - Input: путь и окно.
    /// - Output: запись по пути или nil.
    /// - What: идёт по компонентам пути от окна.
    /// - Dependencies: `AppAccessibilityBridgeData.pathComponents`.
    private func resolve(path: String, window: AXUIElement) -> Entry? {
        guard let components = AppAccessibilityBridgeData.pathComponents(path) else { return nil }
        var current = window
        for (offset, index) in components.enumerated() {
            if offset == 0 {
                guard index == 0 else { return nil }
                continue
            }
            let children = childElements(current)
            guard children.indices.contains(index) else { return nil }
            current = children[index]
        }
        return Entry(
            element: current,
            path: path,
            index: -1,
            role: stringAttribute(current, kAXRoleAttribute) ?? "",
            title: stringAttribute(current, kAXTitleAttribute) ?? "",
            description: stringAttribute(current, kAXDescriptionAttribute) ?? "",
            identifier: stringAttribute(current, kAXIdentifierAttribute) ?? "",
            value: stringAttribute(current, kAXValueAttribute) ?? "",
            enabled: boolAttribute(current, kAXEnabledAttribute) ?? true,
            children: childElements(current).count,
            frame: frame(of: current)
        )
    }

    /// Экранный кадр элемента из AXPosition/AXSize (координаты AX:
    /// начало — левый верхний угол экрана).
    ///
    /// - Input: `element` — AX-элемент.
    /// - Output: кадр или nil, если атрибутов нет/они не AXValue.
    /// - What: читает kAXPositionAttribute/kAXSizeAttribute через
    ///   AXValueGetValue; чужие типы значений молча дают nil.
    /// - Dependencies: `attributeReader` (DI-шов), ApplicationServices.
    package func frame(of element: AXUIElement) -> Entry.Frame? {
        /// - Input: имя атрибута.
        /// - Output: точка или nil.
        /// - What: читает AXValue и проверяет тип .cgPoint.
        /// - Dependencies: `attributeReader`, `AXValue`.
        func point(attribute: String) -> CGPoint? {
            guard let raw = attributeReader(element, attribute),
                  CFGetTypeID(raw as CFTypeRef) == AXValueGetTypeID() else { return nil }
            let axValue = unsafeBitCast(raw as CFTypeRef, to: AXValue.self)
            guard AXValueGetType(axValue) == .cgPoint else { return nil }
            var point = CGPoint.zero
            AXValueGetValue(axValue, .cgPoint, &point)
            return point
        }
        /// - Input: имя атрибута.
        /// - Output: размер или nil.
        /// - What: читает AXValue и проверяет тип .cgSize.
        /// - Dependencies: `attributeReader`, `AXValue`.
        func size(attribute: String) -> CGSize? {
            guard let raw = attributeReader(element, attribute),
                  CFGetTypeID(raw as CFTypeRef) == AXValueGetTypeID() else { return nil }
            let axValue = unsafeBitCast(raw as CFTypeRef, to: AXValue.self)
            guard AXValueGetType(axValue) == .cgSize else { return nil }
            var size = CGSize.zero
            AXValueGetValue(axValue, .cgSize, &size)
            return size
        }
        guard let origin = point(attribute: kAXPositionAttribute),
              let size = size(attribute: kAXSizeAttribute) else { return nil }
        return Entry.Frame(
            x: Double(origin.x), y: Double(origin.y),
            width: Double(size.width), height: Double(size.height)
        )
    }

    /// Дочерние элементы: пусто, если AX не отдал список.
    /// - Input: `element` — AXUIElement
    /// - Output: [AXUIElement]
    /// - What: Дочерние элементы: пусто, если AX не отдал список.
    /// - Dependencies: `AXUIElement`
    package func childElements(_ element: AXUIElement) -> [AXUIElement] {
        (attributeReader(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    /// - Input: элемент и атрибут.
    /// - Output: строковое значение или nil.
    /// - What: принимает String и NSNumber.
    /// - Dependencies: `attributeReader`.
    package func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        let value = attributeReader(element, attribute)
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    /// - Input: элемент и атрибут.
    /// - Output: Bool или nil.
    /// - What: кастует значение атрибута.
    /// - Dependencies: `attributeReader`.
    package func boolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool? {
        attributeReader(element, attribute) as? Bool
    }
}
