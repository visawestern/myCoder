import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Мини-каст вкладки браузера: показывает живой кадр из `ScreencastController`
/// и передаёт пользовательский ввод (клик/скролл) в браузер через REST
/// `/act/*` моста. Координаты пересчитываются из размера вью в viewport.
package struct BrowserCastView: NSViewRepresentable {
    package let screencast: ScreencastController
    package let bridge: AntiBrowserAutomationBridge
    /// Кадр передаётся ЗНАЧЕНИЕМ: пока входом был тот же объект контроллера,
    /// SwiftUI считал representable неизменным и не звал `updateNSView` —
    /// каст застывал на первом кадре (живой отчёт 17.12: «только статичная
    /// картинка, не транслирует живую»).
    package let frame: CGImage?
    package let viewportSize: CGSize?

    package init(screencast: ScreencastController, bridge: AntiBrowserAutomationBridge) {
        self.screencast = screencast
        self.bridge = bridge
        self.frame = screencast.frame
        self.viewportSize = screencast.viewportSize
    }

    /// - Input: `context`.
    /// - Output: настроенный CastNSView.
    /// - What: создаёт вью и последовательную очередь ввода.
    /// - Dependencies: `CastNSView`, `SerialInputQueue`.
    package func makeNSView(context: Context) -> CastNSView {
        let view = CastNSView()
        // Ввод строго последовательный: каждый символ — отдельный REST-запрос,
        // и параллельные задачи могли бы переставить буквы местами.
        let inputQueue = SerialInputQueue()
        view.onClick = { point in
            guard let receipt = screencast.inputReceipt else { return }
            inputQueue.run {
                await screencast.performInput(receipt: receipt) { try await bridge.clickAt(x: point.x, y: point.y) }
            }
        }
        view.onScroll = { dx, dy in
            guard let receipt = screencast.inputReceipt else { return }
            inputQueue.run {
                // A fractional scroll may finish without any engine action.
                await screencast.performInput(receipt: receipt, clearOnSuccess: false) { try await bridge.scrollBy(dx: dx, dy: dy) }
            }
        }
        // Ввод с клавиатуры: печать идёт в сфокусированное поле страницы,
        // спецклавиши — отдельными нажатиями. Без этого вход в аккаунт
        // через каст был невозможен (поддерживалась только мышь).
        view.onType = { text in
            guard let receipt = screencast.inputReceipt else { return }
            inputQueue.run {
                await screencast.performInput(receipt: receipt) { try await bridge.typeTextGlobal(text) }
            }
        }
        view.onKey = { key in
            guard let receipt = screencast.inputReceipt else { return }
            inputQueue.run {
                await screencast.performInput(receipt: receipt) { try await bridge.pressKey(key) }
            }
        }
        return view
    }

    /// - Input: NSView и контекст.
    /// - Output: нет.
    /// - What: обновляет кадр, размер viewport и перерисовку.
    /// - Dependencies: `frame`, `viewportSize`.
    package func updateNSView(_ nsView: CastNSView, context: Context) {
        nsView.frameImage = frame
        nsView.viewportSize = viewportSize
        nsView.needsDisplay = true
    }
}

/// Последовательная очередь ввода каста: гарантирует порядок символов и
/// нажатий, чтобы быстрая печать не перемешивалась между REST-запросами.
@MainActor
package final class SerialInputQueue {
    private var tail: Task<Void, Never>?

    /// - Input: операция на main actor.
    /// - Output: нет.
    /// - What: сериализует операции через хвостовую Task.
    /// - Dependencies: `tail`.
    package func run(_ operation: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }
}

/// NSView, рисующий последний кадр каста и ловящий мышь/колесо.
package final class CastNSView: NSView {
    package var frameImage: CGImage?
    /// CSS-размер страницы (то, в чём /act/* принимает координаты).
    package var viewportSize: CGSize?
    package var onClick: ((CGPoint) -> Void)?
    package var onScroll: ((CGFloat, CGFloat) -> Void)?
    package var onType: ((String) -> Void)?
    package var onKey: ((String) -> Void)?

    /// Flipped: Y растёт вниз, как в viewport браузера.
    package override var isFlipped: Bool { true }

    /// Каст принимает клавиатуру, чтобы печатать в поля страницы.
    package override var acceptsFirstResponder: Bool { true }

    /// - Input: `dirtyRect`.
    /// - Output: нет.
    /// - What: рисует кадр в корректной системе координат.
    /// - Dependencies: `frameImage`, `contentRect`, `CGContext`.
    package override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let image = frameImage else { return }
        let rect = contentRect(for: bounds.size, image: image)
        // `CGContext.draw` игнорирует flipped-систему координат NSView и
        // переворачивал весь каст вверх ногами (owner report 2026-12-12:
        // страница Local file отображалась вертикально зеркальной).
        // `NSImage.draw` с `respectFlipped: true` учитывает flippedness
        // вью и рисует кадр как есть; вариант с `from:` без этого флага
        // flippedness игнорирует так же, как CGContext (проверено тестом).
        let nsImage = NSImage(cgImage: image,
                              size: NSSize(width: image.width, height: image.height))
        NSGraphicsContext.current?.imageInterpolation = .high
        nsImage.draw(in: rect, from: .zero, operation: .copy, fraction: 1.0,
                     respectFlipped: true, hints: nil)
    }

    /// Прямоугольник картинки при aspect-fit.
    /// - Input: `size` — CGSize, `image` — CGImage
    /// - Output: CGRect
    /// - What: Прямоугольник картинки при aspect-fit.
    /// - Dependencies: `CGSize`, `CGImage`, `CGRect`
    private func contentRect(for size: CGSize, image: CGImage) -> CGRect {
        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        let scale = min(size.width / imageWidth, size.height / imageHeight)
        let width = imageWidth * scale
        let height = imageHeight * scale
        return CGRect(x: (size.width - width) / 2,
                      y: (size.height - height) / 2,
                      width: width,
                      height: height)
    }

    /// Пересчёт точки вью → точка viewport браузера (CSS-пиксели).
    /// Позиция нормализуется по нарисованному кадру и умножается на CSS-размер:
    /// скриншот на Retina в 2× больше CSS-viewport, и без этого клики уходили
    /// мимо элементов (вдвое дальше к правому нижнему углу).
    /// - Input: `point` — CGPoint
    /// - Output: CGPoint?
    /// - What: Пересчёт точки вью → точка viewport браузера (CSS-пиксели). Позиция нормализуется по нарисованному кадру и умножается на CSS-размер: скриншот на Retina в 2× больше CSS-viewport, и без этого клики уходили мимо элементов (вдвое дальше к правому нижнему углу).
    /// - Dependencies: `CGPoint`, `CGSize`
    private func viewportPoint(from point: CGPoint) -> CGPoint? {
        guard let image = frameImage else { return nil }
        let rect = contentRect(for: bounds.size, image: image)
        guard rect.contains(point) else { return nil }
        let nx = (point.x - rect.minX) / rect.width
        let ny = (point.y - rect.minY) / rect.height
        let css = viewportSize ?? CGSize(width: CGFloat(image.width),
                                         height: CGFloat(image.height))
        return CGPoint(x: nx * css.width, y: ny * css.height)
    }

    /// - Input: `event`.
    /// - Output: нет.
    /// - What: ставит фокус, переводит точку во viewport и зовёт onClick.
    /// - Dependencies: `viewportPoint`, `onClick`.
    package override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if let viewport = viewportPoint(from: point) {
            onClick?(viewport)
        }
    }

    /// - Input: `event`.
    /// - Output: нет.
    /// - What: передаёт дельты прокрутки в onScroll.
    /// - Dependencies: `onScroll`.
    package override func scrollWheel(with event: NSEvent) {
        onScroll?(event.scrollingDeltaX, event.scrollingDeltaY)
    }

    /// - Input: `event`.
    /// - Output: нет.
    /// - What: Cmd+V вставляет строку из pasteboard, иначе передаёт в super.
    /// - Dependencies: `NSPasteboard.general`.
    package override func keyDown(with event: NSEvent) {
        // Cmd+V — вставка из буфера (пароли часто вставляют, а не печатают).
        if event.modifierFlags.contains(.command) {
            if event.charactersIgnoringModifiers?.lowercased() == "v" {
                if let text = NSPasteboard.general.string(forType: .string),
                   !text.isEmpty {
                    onType?(text)
                }
                return
            }
            super.keyDown(with: event)
            return
        }
        // Спецклавиши отправляем именем, остальное — как текст.
        if let key = Self.keyName(for: event.keyCode) {
            onKey?(key)
            return
        }
        if let text = event.characters, !text.isEmpty,
           !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            onType?(text)
            return
        }
        super.keyDown(with: event)
    }

    /// Имена клавиш, которые понимает `/act/key` движка.
    /// - Input: `keyCode` — UInt16
    /// - Output: String?
    /// - What: Имена клавиш, которые понимает `/act/key` движка.
    /// - Dependencies: `UInt16`, `Enter`, `Tab`, `Escape`, `Backspace`, `Delete`
    private static func keyName(for keyCode: UInt16) -> String? {
        switch keyCode {
        case 36, 76: return "Enter"
        case 48: return "Tab"
        case 53: return "Escape"
        case 51: return "Backspace"
        case 117: return "Delete"
        case 123: return "Left"
        case 124: return "Right"
        case 125: return "Down"
        case 126: return "Up"
        case 115: return "Home"
        case 119: return "End"
        case 116: return "PageUp"
        case 121: return "PageDown"
        case 49: return "Space"
        default: return nil
        }
    }
}

/// Владелец скринкаста для панели чата: создаёт контроллер под мост
/// вкладки и включает/выключает трансляцию вместе с жизнью панели.
package struct CastPanelHost: View {
    package let bridge: AntiBrowserAutomationBridge

    @StateObject private var screencast: ScreencastController

    package init(bridge: AntiBrowserAutomationBridge) {
        self.bridge = bridge
        _screencast = StateObject(wrappedValue: ScreencastController(bridge: bridge))
    }

    package var body: some View {
        BrowserCastView(screencast: screencast, bridge: bridge)
            .onAppear { screencast.start() }
            .onDisappear { screencast.stop() }
    }
}

/// Наблюдающая обёртка над `BrowserCastView`: без неё representable не
/// узнавал о новых кадрах (`@Published frame` контроллера никто не слушал,
/// и каст навсегда оставался пустым, пока родитель не перерисуется по
/// другой причине — owner report 14.12, белый хромкаст). Её же использует
/// превью CHROMECAST: раньше оно рисовало `BrowserCastView` напрямую и
/// оставалось чёрным (owner report 15.12).
///
/// Пока кадра нет или снимки падают, поверх каста видна причина
/// (`CastStatusOverlay`), а не пустой прямоугольник.
package struct ObservedBrowserCastView: View {
    @ObservedObject package var screencast: ScreencastController
    package let bridge: AntiBrowserAutomationBridge
    /// Ошибка навигации вкладки (например, локальный файл не открылся).
    package var navigationError: String?
    /// Превью в правой панели: только значок, текст — во всплывающей подсказке.
    package var compact = false

    package var body: some View {
        ZStack(alignment: .top) {
            BrowserCastView(screencast: screencast, bridge: bridge)
            CastStatusOverlay(
                hasFrame: screencast.frame != nil,
                isActive: screencast.isActive,
                problem: navigationError ?? screencast.failure
                    ?? (screencast.inputBlocked ? L.t(AppLocalizationKey.locBrowserInputWrongActiveTab) : nil),
                compact: compact
            )
        }
    }
}

/// Состояние каста поверх картинки: ожидание первого кадра, причина пустого
/// каста или полоса с ошибкой над последним (уже устаревшим) кадром.
private struct CastStatusOverlay: View {
    let hasFrame: Bool
    let isActive: Bool
    let problem: String?
    let compact: Bool

    var body: some View {
        if let problem {
            if hasFrame {
                banner(problem)
            } else {
                blocker(problem)
            }
        } else if !hasFrame {
            if isActive {
                ProgressView()
                    .scaleEffect(compact ? 0.6 : 0.9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if compact {
                Image(systemName: "globe")
            } else {
                Text(L.t(AppLocalizationKey.locBrowserChooseOrStart))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// - Input: текст причины.
    /// - Output: экран вместо пустого каста: значок, заголовок и причина
    ///   (в компактном превью — только значок с подсказкой).
    /// - What: показ, почему браузер не прислал картинку.
    /// - Dependencies: `L.t`, `Color.mimo`.
    private func blocker(_ problem: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .interfaceFont(size: compact ? 16 : 22)
                .foregroundColor(Color.mimo.warning)
            if !compact {
                Text(L.t(AppLocalizationKey.locChromecastNoPicture))
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.textPrimary)
                Text(problem)
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textSecondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
        }
        .padding(compact ? 6 : 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .help(problem)
    }

    /// - Input: текст причины.
    /// - Output: полоса над кадром (в превью — значок в углу).
    /// - What: последний кадр остаётся, но видно, что он не обновляется.
    /// - Dependencies: `Color.mimo`.
    @ViewBuilder
    private func banner(_ problem: String) -> some View {
        if compact {
            Image(systemName: "exclamationmark.triangle.fill")
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.warning)
                .padding(4)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .help(problem)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(Color.mimo.warning)
                Text(problem)
                    .foregroundColor(Color.mimo.textPrimary)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .interfaceFont(size: 11)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.mimo.surface.opacity(0.95))
        }
    }
}

/// A real button opts this tab into capture. Displaying the panel does not
/// start the loop; the right-sidebar thumbnail shares the same controller.
package struct SharedCastPanelHost: View {
    @ObservedObject package var store: WebBrowserCastStore
    @EnvironmentObject private var appState: AppState
    package let config: WebBrowserPanelConfig

    package init(store: WebBrowserCastStore, config: WebBrowserPanelConfig) {
        self.store = store
        self.config = config
    }

    package var body: some View {
        VStack(spacing: 0) {
            if store.config == config {
                browserControls
                browserPreview
            } else {
                passivePreview
            }
        }
        .background(Color.mimo.background)
    }

    private var browserControls: some View {
        HStack {
            if appState.ownsVisibleBrowserTab(config) {
                tabMenu
                Button {
                    chooseLocalFile()
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help(L.t(AppLocalizationKey.locBrowserOpenLocalFile))
                .accessibilityLabel(L.t(AppLocalizationKey.locBrowserOpenLocalFile))
            }
            Spacer()
            Button {
                guard appState.ownsVisibleBrowserTab(config) else { return }
                store.setCasting(!store.isCasting, for: config)
            } label: {
                Label(L.t(store.isCasting ? AppLocalizationKey.locStop : AppLocalizationKey.locChromecast),
                      systemImage: store.isCasting ? "stop.circle" : "dot.radiowaves.left.and.right")
            }
            .buttonStyle(.borderless)
            .disabled(store.isClosing(config))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
    }

    private var tabMenu: some View {
        let available = store.availableTabs(for: config)
        return Menu {
            Button(L.t(AppLocalizationKey.locCloseTab)) {
                Task { @MainActor in
                    guard appState.ownsVisibleBrowserTab(config) else { return }
                    do {
                        guard try await store.closeTab(config), appState.webBrowserPanelConfig == config else { return }
                        if let next = store.availableTabs(for: config).first(where: { $0 != config && !store.isClosing($0) }) {
                            appState.openWebBrowserPanel(next)
                        } else {
                            appState.hideWebBrowserPanel()
                        }
                    } catch {
                        appState.shellActionNotice = error.localizedDescription
                        appState.shellActionNoticeTone = .error
                    }
                }
            }
            .disabled(store.isClosing(config))
            Divider()
            ForEach(available.indices, id: \.self) { index in
                let tab = available[index]
                Button {
                    appState.selectBrowserTab(tab, from: config)
                } label: {
                    let label = index == 0 ? L.t(AppLocalizationKey.locDefault) : String(index + 1)
                    Label(label, systemImage: tab == config ? "checkmark" : "macwindow")
                }
            }
            Divider()
            if store.canAddTab {
                Button(L.t(AppLocalizationKey.locAdd)) { appState.addBrowserTab(from: config) }
            } else {
                Text(L.t(AppLocalizationKey.locBrowserTabLimit))
            }
        } label: {
            Label(L.t(AppLocalizationKey.locBrowserTabs), systemImage: "rectangle.on.rectangle")
        }
        .fixedSize()
    }

    @ViewBuilder
    private var browserPreview: some View {
        if let screencast = store.controller, let bridge = store.bridge {
            ObservedBrowserCastView(screencast: screencast, bridge: bridge, navigationError: store.navigationError)
                // The representable captures the bridge in makeNSView. A
                // different tab must not inherit its predecessor's inputs.
                .id(WebBrowserCastLogic.identity(for: config))
                .allowsHitTesting(store.isCasting)
        } else {
            passivePreview
        }
    }

    private var passivePreview: some View {
        let text = store.config == config
            ? (store.navigationError ?? L.t(AppLocalizationKey.locBrowserChooseOrStart))
            : L.t(AppLocalizationKey.locBrowserChooseOrStart)
        return Label(text, systemImage: "globe")
            .interfaceFont(size: 11)
            .foregroundColor(Color.mimo.textMuted)
            .multilineTextAlignment(.center)
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// - Input: the currently visible scoped tab (captured before presenting a picker).
    /// - Output: loads a chosen previewable local file through the existing bridge.
    /// - What: a successful explicit file preview starts capture. A late choice
    ///   is ignored when the originating chat/tab is no longer visible.
    /// - Dependencies: NSOpenPanel, ChatFileOpenLogic, WebBrowserCastStore.
    private func chooseLocalFile() {
        let origin = config
        guard appState.ownsVisibleBrowserTab(origin) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.html, .pdf, .plainText, .image, .json]
        panel.begin { response in
            Task { @MainActor in
                guard response == .OK, let url = panel.url, url.isFileURL,
                      ChatFileOpenLogic.isPreviewableInBrowser(url),
                      appState.ownsVisibleBrowserTab(origin) else { return }
                await store.navigate(to: url, displayName: url.lastPathComponent, for: origin)
            }
        }
    }
}
