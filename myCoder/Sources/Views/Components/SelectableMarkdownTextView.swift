import SwiftUI
import AppKit
import Quartz

/// Renders a markdown message into ONE selectable text surface.
///
/// The SwiftUI renderer draws every markdown block as its own `Text` view.
/// Each `Text` is a separate selection island, so a drag can never cross a
/// heading, a bullet and the next paragraph — in practice only one line could
/// be selected at a time. This view draws the whole message into a single
/// read-only `NSTextView`: the selection spans the entire answer, Copy yields
/// plain text, and the standard macOS text menu applies to the whole message.
struct SelectableMarkdownTextView: NSViewRepresentable {
    let text: String
    var fontSize: CGFloat = 14
    /// Explicit color for a caller that owns the palette. Nil means "derive
    /// from the live environment", so a theme switch cannot leave stale white
    /// text on a light bubble.
    var textColor: Color? = nil
    var projectRoot: String? = nil
    /// Explicit render profile for the attributed-string cache. Nil means
    /// "follow the current color scheme".
    var isLightInterface: Bool? = nil
    /// Пузырь ассистента: игнорировать узкие transient-proposal SwiftUI
    /// (при стриминге он измеряет строки с proposal 0/71/112/213 на
    /// проходе идеального размера, и строка застревала узкой колонкой —
    /// owner report 14.12). Ширина берётся у платформы-хоста.
    var prefersFullWidth: Bool = false

    @Environment(\.interfaceFontScale) private var interfaceFontScale
    @Environment(\.codeDisplaySettings) private var codeSettings
    @Environment(\.colorScheme) private var colorScheme

    private var scaledFontSize: CGFloat {
        InterfaceTypography.scaled(fontSize, scale: interfaceFontScale)
    }

    private var resolvedTextColor: Color {
        textColor ?? Color.mimo.textPrimary
    }

    private var resolvedIsLight: Bool {
        isLightInterface ?? (colorScheme == .light)
    }

    /// Полный профиль рендера — ключ пула готовых view и кэша attributed.
    private var renderKey: MarkdownAttributedStringBuilder.RenderKey {
        MarkdownAttributedStringBuilder.key(
            text: text,
            fontSize: scaledFontSize,
            textColor: resolvedTextColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: resolvedIsLight
        )
    }

    /// Создаёт текстовую поверхность из пула готовых view.
    ///
    /// - Input: SwiftUI-контекст координатора меню.
    /// - Output: настроенный read-only `PathClickTextView`.
    /// - What: достаёт view из `RenderedTextViewPool` по ключу рендера или
    ///   создаёт новый; вешает координатор меню путей.
    /// - Dependencies: `RenderedTextViewPool`, `FileOpenMenuCoordinator`.
    func makeNSView(context: Context) -> NSTextView {
        // Переиспользуем готовый view с сохранённой TextKit-раскладкой
        // (пул). Если свободного нет — создаём новый.
        let textView = RenderedTextViewPool.shared.dequeue(key: renderKey)
            ?? PathClickTextView()
        textView.renderPoolKey = renderKey
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.allowsUndo = false
        textView.usesFindBar = false
        textView.setContentHuggingPriority(.defaultLow, for: .vertical)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        textView.menuCoordinator = context.coordinator
        // Делегат перехватывает активацию .link путей (clickedOnLink):
        // без этого NSTextView открывает mycoder-file системным диалогом.
        if textView.delegate !== textView {
            textView.delegate = textView
        }
        return textView
    }

    /// Обновляет содержимое текстовой поверхности при смене текста/профиля.
    ///
    /// - Input: существующий view и контекст.
    /// - Output: none; при неизменной строке — ранний выход.
    /// - What: строит attributed из кэша, сохраняет выделение, инвалидирует
    ///   cursor rect'ы ссылок.
    /// - Dependencies: `MarkdownAttributedStringBuilder`, `FileOpenMenuCoordinator`.
    func updateNSView(_ textView: NSTextView, context: Context) {
        guard let pathView = textView as? PathClickTextView else { return }
        pathView.menuCoordinator = context.coordinator
        context.coordinator.projectRoot = projectRoot
        MarkdownAttributedStringBuilder.noteNSViewUpdate()
        let attributed = MarkdownAttributedStringBuilder.cachedBuild(
            text: text,
            fontSize: scaledFontSize,
            textColor: resolvedTextColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: resolvedIsLight
        )
        // Быстрый выход по идентичности кэшированной строки: прежнее
        // `attributedString() != attributed` КОПИРОВАЛО всё хранилище текста
        // и сравнивало его посимвольно на каждом обновлении каждой видимой
        // строки (во время стрима — до 30 раз в секунду).
        guard pathView.renderedAttributed !== attributed else { return }
        pathView.renderedAttributed = attributed
        if pathView.textStorage?.isEqual(to: attributed) == true { return }

        // Keep the user's selection while the answer keeps streaming in.
        let selectedRange = pathView.selectedRange()
        pathView.textStorage?.setAttributedString(attributed)
        if selectedRange.length > 0,
           selectedRange.location + selectedRange.length <= attributed.length {
            pathView.setSelectedRange(selectedRange)
        }
        // Пересчитать курсорные прямоугольники сразу после смены текста:
        // иначе до следующего прохода AppKit держит старые rect'ы и курсор
        // над ссылкой мерцает между «пальцем» и текстовым.
        pathView.window?.invalidateCursorRects(for: pathView)
    }

    /// Измерение текстовой поверхности под предложение SwiftUI.
    ///
    /// - Input: proposal и живое представление.
    /// - Output: размер с высотой по кэшу замеров для выбранной ширины.
    /// - What: proposal=0 нелегитимен и трактуется как отсутствие;
    ///   ассистентский пузырь (`prefersFullWidth`) игнорирует узкие
    ///   transient-proposal идеального прохода и берёт ширину хоста —
    ///   иначе при стриминге строка застревала колонкой 71–213 pt
    ///   (живая диагностика 14.12: proposal=112 при хосте 840).
    /// - Dependencies: `MarkdownAttributedStringBuilder`, `chatHostWidth`.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView textView: NSTextView, context: Context) -> CGSize? {
        // Разрешение ширины (живая диагностика 14.12): SwiftUI на проходе
        // идеального размера шлёт proposal 0/71/112/213/∞. В скролле чата
        // ассистентский пузырь берёт ширину хоста (выделена раскладкой,
        // ограничена клипом) — иначе строка застревала узкой колонкой.
        // Вне скролла — прежнее поведение proposal/bounds: возврат ширины
        // больше proposal там раскачивает shrink-wrap хостинг петлёй роста
        // bounds до ловушки NSLayoutConstraint (тесты прямого хостинга).
        let finiteProposal = proposal.width.flatMap { ($0 > 0 && $0.isFinite) ? $0 : nil }
        let scrollHost = prefersFullWidth ? Self.chatHostWidth(from: textView) : nil
        let width: CGFloat
        // Оверрайд — только для probe-ширин (< 240) и отсутствующих:
        // настоящие proposal раскладки уважаются, иначе при смене ширины
        // (сайдбар) кадр брал устаревшую ширину хоста и текст уезжал
        // под сайдбар (owner report 14.12 вечером).
        if let scrollHost,
           finiteProposal.map({ $0 < 240 && $0 < scrollHost }) ?? true {
            width = scrollHost
        } else if let finiteProposal {
            width = finiteProposal
        } else {
            // proposal 0/∞ вне скролла: прежний путь proposal→bounds
            // (стабилен за счёт кэша высот по той же ширине).
            width = proposal.width ?? textView.bounds.width
        }
        guard width > 0 else { return nil }
        MarkdownAttributedStringBuilder.noteSizeThatFitsCall()
        let height = MarkdownAttributedStringBuilder.cachedMeasuredHeight(
            text: text,
            fontSize: scaledFontSize,
            textColor: resolvedTextColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: resolvedIsLight,
            width: width
        ) {
            MarkdownAttributedStringBuilder.measuredHeight(for: textView, width: width)
        }
        return CGSize(width: width, height: height)
    }

    func makeCoordinator() -> FileOpenMenuCoordinator {
        FileOpenMenuCoordinator()
    }

    /// Ширина непосредственного платформы-хоста: SwiftUI выделяет его
    /// по фактической раскладке. Петля роста bounds, которую давал возврат
    /// этой ширины раньше, шла от сайд-эффекта `setFrameSize` в измерении
    /// (убрана 14.12); без него возврат стабилен и в прямом хостинге.
    private static func chatHostWidth(from textView: NSTextView) -> CGFloat? {
        var ancestor = textView.superview
        while let view = ancestor {
            if view.bounds.width > 0 {
                return view.bounds.width.isFinite ? view.bounds.width : nil
            }
            ancestor = view.superview
        }
        return nil
    }

    /// Строка покидает дерево (LazyVStack уничтожил её): возвращаем view
    /// в пул для повторного использования. Сначала отцепляем, чтобы пул
    /// гарантированно принял его (защита от повторного родительства).
    static func dismantleNSView(_ nsView: NSTextView, coordinator: FileOpenMenuCoordinator) {
        guard let textView = nsView as? PathClickTextView,
              let key = textView.renderPoolKey else { return }
        textView.removeFromSuperview()
        RenderedTextViewPool.shared.enqueue(textView, key: key)
    }
}

final class PathClickTextView: NSTextView, NSTextViewDelegate {
    weak var menuCoordinator: FileOpenMenuCoordinator?
    /// Ключ пула рендера (профиль attributed-строки): нужен, чтобы вернуть
    /// view в `RenderedTextViewPool` из статического `dismantleNSView`.
    var renderPoolKey: MarkdownAttributedStringBuilder.RenderKey?
    /// Последняя установленная строка (экземпляр из кэша рендера): по ней
    /// `updateNSView` без копирования понимает, что менять нечего.
    var renderedAttributed: NSAttributedString?
    private var mouseDownLocation: NSPoint = .zero

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = convert(event.locationInWindow, from: nil)
        // По пути: super.mouseDown активирует .link сразу на нажатии —
        // системный диалог открытия mycoder-file поверх нашего меню
        // (owner report 2026-12-07). Меню показываем на нажатии (как
        // контекстное): показ на mouseUp гасился тем же событием.
        if let path = filePath(at: mouseDownLocation) {
            presentOpenWithMenu(for: path, at: event)
            return
        }
        super.mouseDown(with: event)
    }

    /// Делегат: клик по ссылке-пути обработан нами (меню), системное
    /// открытие URL не выполняем. Подстраховка к mouseDown выше; заодно
    /// покрывает AX-активацию ссылки (VoiceOver/автоматизация).
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let storage = textStorage, storage.length > 0,
              charIndex >= 0, charIndex < storage.length,
              let path = storage.attribute(.chatFilePath, at: charIndex, effectiveRange: nil) as? String
        else {
            MyCoderAPIServer.appendLog("🧭 clickedOnLink: no chatFilePath at \(charIndex)")
            return false
        }
        MyCoderAPIServer.appendLog("🧭 clickedOnLink: path=\(path) idx=\(charIndex)")
        if let layoutManager, let container = textContainer {
            let glyphRect = layoutManager.boundingRect(
                forGlyphRange: NSRange(location: charIndex, length: 1), in: container)
            var viewPoint = glyphRect.origin
            viewPoint.x += textContainerOrigin.x
            viewPoint.y += textContainerOrigin.y
            let windowPoint = convert(viewPoint, to: nil)
            if let window {
                let screen = window.convertToScreen(
                    NSRect(origin: windowPoint, size: .zero)).origin
                menuCoordinator?.presentOpenWithMenu(for: path, at: screen)
            }
        }
        return true
    }

    /// S11: Quick Look ищет контроллер по цепочке респондеров. Поле
    /// ответа — первый респондер, и без этого оно подсовывало панели свою
    /// ссылку `mycoder-file:` вместо файла из меню.
    /// - Input: панель Quick Look.
    /// - Output: true, если в меню пути выбран файл для предпросмотра.
    /// - What: управление панелью берёт поле, но отдаёт координатору.
    /// - Dependencies: `FileOpenMenuCoordinator.hasPreviewItem`.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        menuCoordinator?.hasPreviewItem == true
    }

    /// - Input: панель Quick Look.
    /// - Output: нет.
    /// - What: источник данных — файл, выбранный в меню пути.
    /// - Dependencies: `FileOpenMenuCoordinator.attachPreviewPanel`.
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard let panel else { return }
        menuCoordinator?.attachPreviewPanel(panel)
    }

    /// - Input: панель Quick Look.
    /// - Output: нет.
    /// - What: панель закрыта — ничего не держим.
    /// - Dependencies: нет.
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}

    override func mouseUp(with event: NSEvent) {
        guard event.clickCount == 1 else {
            super.mouseUp(with: event)
            return
        }
        let upLocation = convert(event.locationInWindow, from: nil)
        // Меню уже показано на mouseDown; здесь только глотаем событие,
        // чтобы super не активировал .link и не гасил меню.
        if filePath(at: upLocation) != nil { return }
        super.mouseUp(with: event)
    }

    /// Правый клик по пути показывает то же меню «Открыть с помощью / Finder».
    override func rightMouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let path = filePath(at: point) {
            presentOpenWithMenu(for: path, at: event)
            return
        }
        super.rightMouseUp(with: event)
    }

    /// Показать меню пути в экранных координатах: `NSMenu.popUp` при
    /// `in: nil` ждёт координаты экрана, а `event.locationInWindow` — это
    /// координаты окна. Раньше меню открывалось за пределами видимой
    /// области, поэтому клик «ничего не делал».
    ///
    /// - Parameters:
    ///   - path: абсолютный путь файла или папки.
    ///   - event: событие мыши (для координат и окна).
    private func presentOpenWithMenu(for path: String, at event: NSEvent) {
        guard let window else { return }
        // event.locationInWindow уже в оконных координатах (низ-слева);
        // convertToScreen — канонический перевод в экранные. Ручное
        // сложение с flipped-y текстового вью давало меню в углу окна.
        let screen = window.convertToScreen(
            NSRect(origin: event.locationInWindow, size: .zero)).origin
        menuCoordinator?.presentOpenWithMenu(for: path, at: screen)
    }

    private func filePath(at point: NSPoint) -> String? {
        guard let layoutManager, let container = textContainer else { return nil }
        let index = layoutManager.characterIndex(
            for: point,
            in: container,
            fractionOfDistanceBetweenInsertionPoints: nil
        )
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let clamped = min(index, storage.length - 1)
        // Прямой путь: атрибут `.chatFilePath`. Запасной вариант — ссылка
        // своей схемы `mycoder-file` (если атрибут по какой-то причине не
        // доехал, но ссылка есть).
        if let path = storage.attribute(.chatFilePath, at: clamped, effectiveRange: nil) as? String {
            return path
        }
        let link = storage.attribute(.link, at: clamped, effectiveRange: nil)
        return ChatFileLinkLogic.path(fromLink: link)
    }

    /// Курсор: текстовый (I-beam) на всём тексте, палец поверх кликабельных
    /// токенов (пути `.chatFilePath` и любые ссылки `.link`). Стандартный
    /// вызов `super` не используется: порядок его внутренних rect'ов не
    /// гарантирован, и он может перебивать «палец» текстовым курсором —
    /// отсюда мерцание. Здесь явно: сначала I-beam на весь `bounds`, затем
    /// поверх — рука на ссылках. Rect'ы руки расширяются на 1.5 pt, чтобы не
    /// было зазоров между глифами.
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
        guard let storage = textStorage, storage.length > 0 else { return }
        storage.enumerateAttribute(.chatFilePath, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value as? String != nil else { return }
            self.addPointingHandRects(for: range)
        }
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            self.addPointingHandRects(for: range)
        }
    }

    /// True, когда точка (в координатах окна) находится над кликабельным
    /// токеном — путём или ссылкой. Используется `StuckCursorFix`, чтобы НЕ
    /// перебивать «палец» текстовым курсором: cursor rect уже поставил руку.
    ///
    /// Вход: точка в координатах окна.
    /// Выход: true над путём/ссылкой.
    /// Зависимости: `filePath(at:)`, TextKit.
    func canShowPointingHand(at pointInWindow: NSPoint) -> Bool {
        let local = convert(pointInWindow, from: nil)
        if filePath(at: local) != nil { return true }
        guard let layoutManager, let container = textContainer else { return false }
        let index = layoutManager.characterIndex(
            for: local,
            in: container,
            fractionOfDistanceBetweenInsertionPoints: nil
        )
        guard let storage = textStorage, storage.length > 0 else { return false }
        let clamped = min(index, storage.length - 1)
        return storage.attribute(.link, at: clamped, effectiveRange: nil) != nil
    }

    /// Добавить cursor-прямоугольники «пальца» для диапазона символов.
    ///
    /// Вход: `range` — диапазон кликабельного пути.
    /// Выход: нет (side effect: `addCursorRect`).
    /// Зависимости: `layoutManager`, `textContainer`, `CursorRectGeometry`.
    private func addPointingHandRects(for range: NSRange) {
        guard let layoutManager, let container = textContainer else { return }
        layoutManager.enumerateEnclosingRects(
            forGlyphRange: range,
            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
            in: container
        ) { rect, _ in
            self.addCursorRect(
                CursorRectGeometry.expanded(rect, by: 1.5, within: self.bounds),
                cursor: .pointingHand
            )
        }
    }
}

/// Builds the attributed string of a markdown message and measures its height.
/// Live counters for the markdown render and layout caches.
///
/// A scrolling stall has exactly two expensive candidates on the main thread:
/// parsing a message into an attributed string, and TextKit laying that string
/// out at the current width. Guessing between them is not acceptable, so the
/// counters are exposed through `GET /api/markdown-perf` and verified with a
/// real scroll pass.
struct MarkdownRenderStats: Equatable {
    var cacheHits = 0
    var cacheMisses = 0
    var buildCount = 0
    var buildTotalMilliseconds = 0.0
    var buildMaxMilliseconds = 0.0
    var prewarmRuns = 0
    var prewarmBuilt = 0
    var heightHits = 0
    var heightMisses = 0
    var heightTotalMilliseconds = 0.0
    var heightMaxMilliseconds = 0.0
    var cacheEntries = 0
    var cacheCharacters = 0
    var heightEntries = 0
    var nsViewUpdates = 0
    var sizeThatFitsCalls = 0

    var dictionary: [String: Any] {
        [
            "cacheHits": cacheHits,
            "cacheMisses": cacheMisses,
            "buildCount": buildCount,
            "buildTotalMs": (buildTotalMilliseconds * 1000).rounded() / 1000,
            "buildMaxMs": (buildMaxMilliseconds * 1000).rounded() / 1000,
            "prewarmRuns": prewarmRuns,
            "prewarmBuilt": prewarmBuilt,
            "heightHits": heightHits,
            "heightMisses": heightMisses,
            "heightTotalMs": (heightTotalMilliseconds * 1000).rounded() / 1000,
            "heightMaxMs": (heightMaxMilliseconds * 1000).rounded() / 1000,
            "cacheEntries": cacheEntries,
            "cacheCharacters": cacheCharacters,
            "heightEntries": heightEntries,
            "nsViewUpdates": nsViewUpdates,
            "sizeThatFitsCalls": sizeThatFitsCalls
        ]
    }
}

enum MarkdownAttributedStringBuilder {
    // MARK: - Render cache
    //
    // Building the attributed string is expensive (parser + regex + syntax
    // highlighting), and TextKit laying it out at a width is expensive again.
    // Both used to run on the main thread every time a lazy row materialized,
    // which is what made scrolling "stall" at the boundary of a big message.
    //
    // Two caches now sit in front of that work:
    //   * attributed strings, keyed by everything that changes the output;
    //   * measured heights, keyed by the same profile plus the layout width.
    //
    // Both are written from the main thread (row updates) and from a utility
    // task (prewarm), so every access is guarded by `cacheLock`. Eviction is
    // FIFO with a character budget: large chats cannot grow the cache without
    // bound, and an entry larger than the whole budget is still kept because
    // it is exactly the message the user is scrolling through.

    /// Snapshot every prose color from the explicit render profile. Reading
    /// mutable Color.mimo tokens here let an off-main prewarm mix themes and
    /// store that result under a key which only described isLightInterface.
    struct InterfacePalette {
        let muted: NSColor
        let border: NSColor
        let brand: NSColor
        let thinking: NSColor

        init(isLight: Bool) {
            // Exact Sci-Fi Light/Dark values from MiMoColors. That API exposes
            // only global theme-dependent getters, so it cannot be queried by
            // a renderer whose explicit profile may differ from global state.
            muted = NSColor(isLight
                ? Color(red: 0.28, green: 0.38, blue: 0.52)
                : Color(red: 0.431, green: 0.463, blue: 0.506))
            border = NSColor(isLight
                ? Color(red: 0.62, green: 0.74, blue: 0.88)
                : Color(red: 0.188, green: 0.212, blue: 0.239))
            // These design tokens are immutable and shared by both themes.
            brand = NSColor(Color.mimo.brand)
            thinking = NSColor(Color.mimo.thinking)
        }
    }

    struct RenderKey: Hashable {
        let text: String
        let fontSize: CGFloat
        let textColorRGBA: UInt32
        let isLight: Bool
        let lightTheme: String
        let darkTheme: String
        let codeFontSize: Int
        let showLineNumbers: Bool
        let wrapLongLines: Bool
        let projectRoot: String?
    }

    struct HeightKey: Hashable {
        let render: RenderKey
        let width: CGFloat
    }

    static let cacheLock = NSLock()
    static var cache: [RenderKey: NSAttributedString] = [:]
    static var cacheOrder: [RenderKey] = []
    static var cacheCharacters = 0
    /// C5 (2026-12-12): лента — вся сессия, без пагинации. 120 разметок и
    /// 300 высот вытеснялись за один проход по длинному чату, и прокрутка
    /// назад заново парсила и мерила текст на главном потоке. Память по-
    /// прежнему держит `maxCacheCharacters`.
    static let maxCacheEntries = 800
    static let maxCacheCharacters = 16_000_000

    static var heightCache: [HeightKey: CGFloat] = [:]
    static var heightOrder: [HeightKey] = []
    static let maxHeightEntries = 4000

    static var stats = MarkdownRenderStats()

    static func rgba(_ color: Color) -> UInt32 {
        let ns = NSColor(color).usingColorSpace(.sRGB)
        let r = UInt32(max(0, min(1, ns?.redComponent ?? 0)) * 255)
        let g = UInt32(max(0, min(1, ns?.greenComponent ?? 0)) * 255)
        let b = UInt32(max(0, min(1, ns?.blueComponent ?? 0)) * 255)
        let a = UInt32(max(0, min(1, ns?.alphaComponent ?? 1)) * 255)
        return (r << 24) | (g << 16) | (b << 8) | a
    }

    static func key(
        text: String,
        fontSize: CGFloat,
        textColor: Color,
        projectRoot: String?,
        codeSettings: CodeDisplaySettings,
        isLightInterface: Bool
    ) -> RenderKey {
        RenderKey(
            text: text,
            fontSize: fontSize,
            textColorRGBA: rgba(textColor),
            isLight: isLightInterface,
            lightTheme: codeSettings.lightThemeName,
            darkTheme: codeSettings.darkThemeName,
            codeFontSize: codeSettings.fontSize,
            showLineNumbers: codeSettings.showLineNumbers,
            wrapLongLines: codeSettings.wrapLongLines,
            projectRoot: projectRoot
        )
    }

    static func evictIfNeededLocked() {
        while (cache.count > maxCacheEntries || cacheCharacters > maxCacheCharacters),
              cacheOrder.count > 1 {
            let victim = cacheOrder.removeFirst()
            if let removed = cache.removeValue(forKey: victim) {
                cacheCharacters -= removed.length
            }
        }
    }

    /// Build from cache when possible. Identical output to `build`.
}
