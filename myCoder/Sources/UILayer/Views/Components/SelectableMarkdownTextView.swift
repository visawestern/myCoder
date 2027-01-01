import SwiftUI
import AppKit

/// Renders a markdown message into ONE selectable text surface.
///
/// The SwiftUI renderer draws every markdown block as its own `Text` view.
/// Each `Text` is a separate selection island, so a drag can never cross a
/// heading, a bullet and the next paragraph — in practice only one line could
/// be selected at a time. This view draws the whole message into a single
/// read-only `NSTextView`: the selection spans the entire answer, Copy yields
/// plain text, and the standard macOS text menu applies to the whole message.
package struct SelectableMarkdownTextView: View {
    package let text: String
    package var fontSize: CGFloat = 14
    /// Explicit color for a caller that owns the palette. Nil means "derive
    /// from the live environment", so a theme switch cannot leave stale white
    /// text on a light bubble.
    package var textColor: Color? = nil
    package var projectRoot: String? = nil
    /// Explicit render profile for the attributed-string cache. Nil means
    /// "follow the current color scheme".
    package var isLightInterface: Bool? = nil
    /// Пузырь ассистента: игнорировать узкие transient-proposal SwiftUI
    /// (при стриминге он измеряет строки с proposal 0/71/112/213 на
    /// проходе идеального размера, и строка застревала узкой колонкой —
    /// owner report 14.12). Ширина берётся у платформы-хоста.
    package var prefersFullWidth: Bool = false
    /// A standalone passive host can supply an immutable appearance without
    /// reading the application's current theme or language preferences.
    private var appearance: PassiveRenderAppearance? = nil

    package init(text: String, fontSize: CGFloat = 14, textColor: Color? = nil, projectRoot: String? = nil, isLightInterface: Bool? = nil, prefersFullWidth: Bool = false) {
        self.text = text
        self.fontSize = fontSize
        self.textColor = textColor
        self.projectRoot = projectRoot
        self.isLightInterface = isLightInterface
        self.prefersFullWidth = prefersFullWidth
    }

    package init(text: String, fontSize: CGFloat = 14, textColor: Color? = nil,
                 projectRoot: String, isLightInterface: Bool? = nil,
                 prefersFullWidth: Bool = false, appearance: PassiveRenderAppearance) {
        self.init(text: text, fontSize: fontSize, textColor: textColor,
                  projectRoot: projectRoot, isLightInterface: isLightInterface,
                  prefersFullWidth: prefersFullWidth)
        self.appearance = appearance
    }

    @Environment(\.interfaceFontScale) private var interfaceFontScale
    @Environment(\.codeDisplaySettings) private var codeSettings
    @Environment(\.colorScheme) private var colorScheme
    /// Пул текстовых view окна; без контейнера view создаются заново.
    @Environment(AppUIServices.self) private var uiServices: AppUIServices?
    @Environment(\.passiveTextPoolOwnerID) private var passivePoolOwnerID
    @Environment(\.passiveTextPoolReturnAuthorization) private var passivePoolReturnAuthorization
    @Environment(\.passiveLazyOwnedTextVisit) private var lazyVisit
    @Environment(\.passiveTextPoolRowReceipt) private var passiveRowReceipt
    @Environment(\.browserFileMenuCapture) var browserFileMenuCapture
    @Environment(\.passiveVisibleProseRowTicket) private var proseTimingTicket
    @Environment(\.passiveVisibleProseFixtureTiming) private var fixtureProseTiming

    private var scopedRowReceipt: PassiveTextPoolRowReceipt? {
        guard let passiveRowReceipt, let passivePoolOwnerID,
              passiveRowReceipt.display.windowID == passivePoolOwnerID else { return nil }
        return passiveRowReceipt
    }

    private var scaledFontSize: CGFloat {
        InterfaceTypography.scaled(fontSize, scale: interfaceFontScale)
    }

    private var resolvedTextColor: Color {
        textColor ?? appearance?.color(\.textPrimary) ?? Color.mimo.textPrimary
    }

    private var resolvedIsLight: Bool {
        isLightInterface ?? appearance?.theme.isLight ?? (colorScheme == .light)
    }

    /// Полный профиль рендера — ключ пула готовых view и кэша attributed.
    private var renderKey: MarkdownAttributedStringBuilder.RenderKey {
        MarkdownAttributedStringBuilder.key(
            text: text,
            fontSize: scaledFontSize,
            textColor: resolvedTextColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: resolvedIsLight,
            appThemeOverride: appearance?.theme
        )
    }

    package var body: some View {
        if let visit = lazyVisit, let receipt = scopedRowReceipt, let pool = uiServices?.textViewPool,
           let authorization = passivePoolReturnAuthorization,
           authorization.ownerID == passivePoolOwnerID, authorization.isAuthorized(for: pool) {
            PassiveOwnedMarkdownTextRepresentable(visit: visit, receipt: receipt,
                makeLeaf: makeLeaf, updateLeaf: updateLeaf, measureLeaf: measureLeaf,
                makeMenuCoordinator: makeCoordinator)
        } else {
            DirectSelectableMarkdownText(renderer: self)
        }
    }

    /// Создаёт текстовую поверхность из пула готовых view.
    ///
    /// - Input: SwiftUI-контекст координатора меню.
    /// - Output: настроенный read-only `PathClickTextView`.
    /// - What: достаёт view из `RenderedTextViewPool` по ключу рендера или
    ///   создаёт новый; вешает координатор меню путей.
    /// - Dependencies: `RenderedTextViewPool`, `FileOpenMenuCoordinator`.
    func makeLeaf(_ coordinator: FileOpenMenuCoordinator) -> PathClickTextView {
        // Переиспользуем готовый view с сохранённой TextKit-раскладкой
        // (пул). Если свободного нет — создаём новый.
        let pool = uiServices?.textViewPool
        let cached: PathClickTextView?
        if let authorization = passivePoolReturnAuthorization {
            // Never downgrade an expired scoped lease to anonymous reuse.
            cached = authorization.ownerID == passivePoolOwnerID
                ? pool?.dequeue(key: renderKey, authorization: authorization) : nil
        } else {
            cached = pool?.dequeue(key: renderKey, owner: passivePoolOwnerID)
        }
        let textView = cached ?? PathClickTextView()
        textView.clearProseTiming()
        textView.renderPoolKey = renderKey
        textView.renderPool = pool
        textView.renderPoolOwnerID = passivePoolOwnerID
        textView.renderPoolReturnAuthorization = passivePoolReturnAuthorization
        textView.renderPoolRowReceipt = scopedRowReceipt
        textView.beginPoolMount()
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
        textView.menuCoordinator = coordinator
        textView.retireBrowserFileMenuOrigin()
        bindBrowserFileMenuOrigin(textView)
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
    func updateLeaf(_ pathView: PathClickTextView, _ coordinator: FileOpenMenuCoordinator) {
        if pathView.proseTimingTicket != nil { pathView.clearProseTiming() }
        defer {
            pathView.bindProseTimingIfAccepted(ticket: proseTimingTicket,
                timing: uiServices?.visibleProseOpeningTiming ?? fixtureProseTiming)
        }
        pathView.menuCoordinator = coordinator
        // The current frame can update without replacing its attributed content.
        // Missing or inconsistent scope must not retain a previous row receipt.
        pathView.renderPoolRowReceipt = pathView.renderPoolOwnerID == passivePoolOwnerID
            ? scopedRowReceipt : nil
        coordinator.projectRoot = projectRoot
        bindBrowserFileMenuOrigin(pathView)
        MarkdownAttributedStringBuilder.noteNSViewUpdate()
        let built = MarkdownAttributedStringBuilder.cachedBuildWithKey(
            text: text,
            fontSize: scaledFontSize,
            textColor: resolvedTextColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: resolvedIsLight,
            appThemeOverride: appearance?.theme
        )
        // SwiftUI can keep this native view through text/profile changes.
        // Return it to the pool under the actual rendered key, including when
        // the attributed content matches and the following guard returns early.
        pathView.renderPoolKey = built.key
        let attributed = built.attributed
        // Быстрый выход по идентичности кэшированной строки: прежнее
        // `attributedString() != attributed` КОПИРОВАЛО всё хранилище текста
        // и сравнивало его посимвольно на каждом обновлении каждой видимой
        // строки (во время стрима — до 30 раз в секунду).
        guard AttributedViewUpdateLogic.needsReplacement(
            attributed, previous: pathView.renderedAttributed,
            didReceive: { pathView.renderedAttributed = $0 },
            contentMatches: { pathView.textStorage?.isEqual(to: $0) == true }
        ) else { return }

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
    func measureLeaf(_ proposal: ProposedViewSize, _ textView: PathClickTextView) -> CGSize? {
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
            width: width,
            appThemeOverride: appearance?.theme
        ) {
            MarkdownAttributedStringBuilder.measuredHeight(for: textView, width: width)
        }
        return CGSize(width: width, height: height)
    }

    /// - Input: нет.
    /// - Output: координатор меню открытия файлов.
    /// - What: создаёт `FileOpenMenuCoordinator`.
    /// - Dependencies: `FileOpenMenuCoordinator`.
    package func makeCoordinator() -> FileOpenMenuCoordinator {
        let coordinator = FileOpenMenuCoordinator()
        if let appearance {
            coordinator.localize = { appearance.text($0) }
        }
        return coordinator
    }

    /// Ширина непосредственного платформы-хоста: SwiftUI выделяет его
    /// по фактической раскладке. Петля роста bounds, которую давал возврат
    /// этой ширины раньше, шла от сайд-эффекта `setFrameSize` в измерении
    /// (убрана 14.12); без него возврат стабилен и в прямом хостинге.
    /// - Input: `textView` — NSTextView
    /// - Output: CGFloat?
    /// - What: Ширина непосредственного платформы-хоста: SwiftUI выделяет его по фактической раскладке. Петля роста bounds, которую давал возврат этой ширины раньше, шла от сайд-эффекта `setFrameSize` в измерении (убрана 14.12); без него возврат стабилен и в прямом хостинге.
    /// - Dependencies: `NSTextView`
    private static func chatHostWidth(from textView: NSTextView) -> CGFloat? {
        var ancestor = textView.superview
        if ancestor is PassiveOwnedMarkdownTextHost { ancestor = ancestor?.superview }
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
    /// - Input: `nsView` — NSTextView, `coordinator` — FileOpenMenuCoordinator
    /// - Output: нет
    /// - What: Строка покидает дерево (LazyVStack уничтожил её): возвращаем view в пул для повторного использования. Сначала отцепляем, чтобы пул гарантированно принял его (защита от повторного родительства).
    /// - Dependencies: `NSTextView`, `FileOpenMenuCoordinator`, `PathClickTextView`, `PathClickTextView.renderPool`
    package static func dismantleNSView(_ nsView: NSTextView, coordinator: FileOpenMenuCoordinator) {
        guard let textView = nsView as? PathClickTextView else { return }
        textView.clearProseTiming()
        textView.retireBrowserFileMenuOrigin()
        guard let key = textView.renderPoolKey else { return }
        textView.removeFromSuperview()
        textView.retirePoolMountForNativeReturn()
        if let authorization = textView.renderPoolReturnAuthorization {
            guard authorization.ownerID == textView.renderPoolOwnerID else { return }
            textView.renderPool?.enqueue(textView, key: key, authorization: authorization,
                                         rowReceipt: textView.renderPoolRowReceipt)
        } else {
            textView.renderPool?.enqueue(textView, key: key, owner: textView.renderPoolOwnerID,
                                         rowReceipt: textView.renderPoolRowReceipt)
        }
    }
}
