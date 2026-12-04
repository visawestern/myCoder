import SwiftUI
import AppKit

/// Чистая логика полосы вкладок в строке заголовка окна.
///
/// Вкладки занимают всю строку заголовка сразу за «светофором» (как вкладки
/// браузера): буква-аватар проекта, имя, выделение текущей, тонкие
/// разделители между невыделенными соседями и «+» в правом конце.
enum TitlebarTabsLogic {
    /// Высота содержимого вкладки в строке `unifiedCompact`.
    static let tabHeight: CGFloat = 28
    static let minTabWidth: CGFloat = 120
    static let maxTabWidth: CGFloat = 230
    /// Место под «светофор» и левый отступ строки заголовка.
    static let trafficLightsInset: CGFloat = 92
    /// Правое поле, без которого toolbar item не помещается в строку заголовка
    /// даже при «идеальной» ширине: AppKit выносит его целиком в overflow.
    static let toolbarTrailingInset: CGFloat = 48
    /// Закреплённая кнопка «+» в НАЧАЛЕ полосы (owner directive 2026-12-03:
    /// вкладки прокручиваются, кнопка стоит на месте).
    static let controlsReserve: CGFloat = 28
    /// Видно максимум столько вкладок, остальные уезжают в горизонтальную
    /// прокрутку — как вкладки браузера (owner directive 2026-12-03).
    static let tabsPerRowLimit: Int = 10
    /// Ширина одной стрелки карусели. Стрелки стоят по краям вьюпорта и
    /// занимают место только при реальном переполнении.
    static let carouselArrowWidth: CGFloat = 18
    /// Разделитель между вкладками: входит в ширину ячейки, чтобы сумма
    /// вкладок никогда не превышала вьюпорт из-за незаметного 1pt.
    static let tabSeparatorWidth: CGFloat = 1
    /// Рамка выделенной вкладки.
    static let selectionBorderWidth: CGFloat = 1.5

    /// - Input: ширина окна.
    /// - Output: полная ширина полосы вкладок за «светофором».
    /// - What: вычитает «светофор» и обязательное правое поле toolbar:
    ///   иначе элемент не помещается в строку заголовка и AppKit скрывает
    ///   его во всплывающее overflow-меню.
    /// - Dependencies: нет.
    static func stripWidth(windowWidth: CGFloat) -> CGFloat {
        max(controlsReserve + minTabWidth,
            windowWidth - trafficLightsInset - toolbarTrailingInset)
    }

    /// - Input: полная ширина полосы (`stripWidth`).
    /// - Output: ширина прокручиваемой части за вычетом закреплённой «+».
    /// - What: место под «+» закреплено в начале — прокрутка его не занимает.
    /// - Dependencies: нет.
    static func tabsViewportWidth(available: CGFloat) -> CGFloat {
        max(minTabWidth, available - controlsReserve)
    }

    /// - Input: доступная ширина и число вкладок.
    /// - Output: ширина одной вкладки в пределах [min, max].
    /// - What: вкладки делят видимую часть, но не больше `tabsPerRowLimit`
    ///   в ряд; остальные уходят в прокрутку, а вкладка не сжимается ниже
    ///   `minTabWidth`.
    /// - Dependencies: нет.
    static func tabWidth(available: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return maxTabWidth }
        let visible = min(count, tabsPerRowLimit)
        return min(maxTabWidth, max(minTabWidth, available / CGFloat(visible)))
    }

    /// Окно карусели: какие вкладки видимы при текущем сдвиге.
    ///
    /// - Input: `count` — всего вкладок; `limit` — сколько видно; `start` —
    ///   индекс первой видимой.
    /// - Output: полуинтервал `[start, end)` видимых вкладок.
    /// - What: сдвиг зажат в `[0, count-limit]`, поэтому окно всегда полное,
    ///   пока вкладок больше лимита; пустая полоса даёт `(0, 0)`.
    /// - Dependencies: нет (чистая функция).
    static func carouselWindow(count: Int, limit: Int, start: Int) -> (start: Int, end: Int) {
        let lim = max(1, limit)
        let maxStart = max(0, count - lim)
        let s = min(max(0, start), maxStart)
        return (s, min(count, s + lim))
    }

    /// Сдвиг окна, при котором выбранная вкладка оказывается видимой.
    ///
    /// - Input: `selected` — индекс выбранной; `count`, `limit`, `currentStart`.
    /// - Output: новый сдвиг; если выбранная уже видна — сдвиг не меняется.
    /// - What: выбранная слева от окна → окно начинается с неё; справа —
    ///   окно заканчивается ею. Меньше вкладок, чем лимит — всегда с 0.
    /// - Dependencies: нет (чистая функция).
    static func carouselStartToReveal(selected: Int, count: Int, limit: Int, currentStart: Int) -> Int {
        guard count > limit else { return 0 }
        if selected < currentStart { return max(0, selected) }
        if selected >= currentStart + limit { return max(0, selected - limit + 1) }
        return currentStart
    }

    /// Можно ли прокрутить карусель влево/вправо.
    static func carouselCanPageBack(start: Int) -> Bool { start > 0 }
    static func carouselCanPageForward(start: Int, count: Int, limit: Int) -> Bool {
        start + limit < count
    }

    /// Готовая раскладка карусели: всё, что нужно виду, чтобы нарисовать
    /// полосу ровно в отведённой строке заголовка.
    ///
    /// `totalWidth` — это ширина, которую полоса запрашивает у тулбара.
    /// Она НИКОГДА не больше `stripWidth`: если содержимое не помещается,
    /// AppKit выбрасывает toolbar item в overflow-меню — именно так полоса
    /// «исчезала» при большом числе вкладок.
    struct CarouselLayout: Equatable {
        /// Полная ширина строки заголовка за «светофором».
        let stripWidth: CGFloat
        /// Ширина, которую занимает полоса (≤ `stripWidth`).
        let totalWidth: CGFloat
        /// «+» и, при переполнении, две стрелки.
        let controlsWidth: CGFloat
        /// Место под сами вкладки между контролами.
        let viewportWidth: CGFloat
        /// Ширина одной вкладки (≥ `minTabWidth`).
        let tabWidth: CGFloat
        /// Сколько вкладок реально помещается и видно.
        let visibleCount: Int
        /// Есть вкладки за пределами видимого окна.
        let hasOverflow: Bool
        /// Стрелки показаны (переполнение есть и место под них есть).
        let showsArrows: Bool
        /// Всего вкладок.
        let count: Int
        /// Первая видимая вкладка.
        let start: Int
        /// Полуинтервал видимых вкладок `[start, end)`.
        let end: Int
        /// Шаг стрелок: листаем почти на страницу, оставляя одну вкладку
        /// для контекста — как в браузерах.
        var pageStep: Int { max(1, visibleCount - 1) }
        var canPageBack: Bool { start > 0 }
        var canPageForward: Bool { end < count }
    }

    /// Собирает раскладку карусели из ширины окна, числа вкладок и сдвига.
    ///
    /// - Input: `windowWidth` — ширина окна; `count` — всего вкладок;
    ///   `start` — желаемый индекс первой видимой.
    /// - Output: раскладка с гарантией `totalWidth ≤ stripWidth`.
    /// - What: сначала считает, сколько вкладок помещается без стрелок;
    ///   если все не влезают — резервирует место под две стрелки и
    ///   пересчитывает вместимость. Ширина вкладки не опускается ниже
    ///   `minTabWidth`; когда даже одна минимальная вкладка не влезает
    ///   (совсем узкое окно), стрелки не рисуются, чтобы не вытолкнуть
    ///   содержимое за край.
    /// - Dependencies: `stripWidth`, `carouselWindow` (чистые функции).
    static func carouselLayout(windowWidth: CGFloat, count: Int, start: Int) -> CarouselLayout {
        let total = max(0, count)
        let strip = stripWidth(windowWidth: windowWidth)
        let cellMin = minTabWidth + tabSeparatorWidth

        /// Сколько целых ячеек «вкладка + разделитель» влезает во вьюпорт.
        func capacity(_ viewport: CGFloat) -> Int {
            max(0, Int(viewport / cellMin))
        }

        let plainViewport = max(0, strip - controlsReserve)
        let plainCapacity = min(tabsPerRowLimit, capacity(plainViewport))
        let arrowViewport = max(0, strip - controlsReserve - carouselArrowWidth * 2)
        let arrowCapacity = min(tabsPerRowLimit, capacity(arrowViewport))

        let needsPaging = total > plainCapacity
        let showsArrows = needsPaging && arrowCapacity > 0
        let visible = needsPaging
            ? max(1, min(total, arrowCapacity))
            : min(total, plainCapacity)

        let controls = controlsReserve + (showsArrows ? carouselArrowWidth * 2 : 0)
        let viewport = max(0, strip - controls)
        // Делим вьюпорт на равные ячейки; разделитель входит в ячейку.
        let width: CGFloat = visible > 0
            ? min(maxTabWidth, max(minTabWidth, viewport / CGFloat(visible) - tabSeparatorWidth))
            : maxTabWidth
        let content = CGFloat(visible) * (width + tabSeparatorWidth)
        let window = carouselWindow(count: total, limit: max(visible, 1), start: start)

        return CarouselLayout(
            stripWidth: strip,
            totalWidth: min(strip, controls + content),
            controlsWidth: controls,
            viewportWidth: viewport,
            tabWidth: width,
            visibleCount: visible,
            hasOverflow: total > visible,
            showsArrows: showsArrows,
            count: total,
            start: window.start,
            end: window.end)
    }

    /// Состав действий контекстного меню вкладки (owner directive 2026-12-04:
    /// набор как у вкладок браузера — правый клик по вкладке).
    ///
    /// - Input: `openTabCount` — сколько вкладок открыто; `index` — позиция
    ///   вкладки, по которой открыто меню.
    /// - Output: какие действия доступны: закрыть эту вкладку, закрыть
    ///   остальные, закрыть вкладки справа, закрыть все.
    /// - What: «остальные» — при двух и более вкладках; «справа» — только
    ///   если вкладка не последняя; при пустой полосе нечего закрывать вовсе.
    /// - Dependencies: нет (чистая функция).
    static func contextMenuActions(openTabCount: Int, index: Int) -> (
        closeTab: Bool, closeOthers: Bool, closeToRight: Bool, closeAll: Bool
    ) {
        let count = max(0, openTabCount)
        let position = min(max(0, index), max(0, count - 1))
        return (
            closeTab: count > 0,
            closeOthers: count > 1,
            closeToRight: count > 0 && position < count - 1,
            closeAll: count > 0
        )
    }

    /// - Input: имя проекта.
    /// - Output: одна заглавная буква для аватара (или «•» для пустого имени).
    /// - Dependencies: нет.
    static func initial(of name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .first(where: { $0.isLetter || $0.isNumber }) else { return "•" }
        return String(first).uppercased()
    }

    /// - Input: id проекта и размер палитры.
    /// - Output: стабильный индекс цвета аватара.
    /// - What: сумма скаляров Unicode (не `hashValue`, он меняется между
    ///   запусками) — у проекта всегда один и тот же цвет.
    /// - Dependencies: нет.
    static func colorIndex(for id: String, paletteCount: Int) -> Int {
        guard paletteCount > 0 else { return 0 }
        let sum = id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fff_ffff }
        return sum % paletteCount
    }

    /// - Input: индекс вкладки, индекс выбранной вкладки и их число.
    /// - Output: true — после вкладки рисуется разделитель.
    /// - What: разделитель стоит только между двумя невыделенными вкладками.
    /// - Dependencies: нет.
    static func showsSeparator(after index: Int, selectedIndex: Int?, count: Int) -> Bool {
        guard index >= 0, index < count - 1 else { return false }
        return index != selectedIndex && index + 1 != selectedIndex
    }
}


/// Полоса вкладок ЧАТОВ в строке заголовка окна (toolbar `unifiedCompact`).
/// Имя оставлено прежним: на него ссылается диагностика `ui.titlebar`.
struct NativeTitlebarTabsContent: View {
    @EnvironmentObject var appState: AppState
    let windowWidth: CGFloat
    /// Сдвиг карусели: индекс первой видимой вкладки.
    @State private var carouselStart = 0

    static let palette: [Color] = [
        Color(red: 0.16, green: 0.55, blue: 0.62),
        Color(red: 0.70, green: 0.38, blue: 0.24),
        Color(red: 0.34, green: 0.36, blue: 0.78),
        Color(red: 0.24, green: 0.58, blue: 0.36),
        Color(red: 0.62, green: 0.30, blue: 0.56),
        Color(red: 0.45, green: 0.47, blue: 0.52)
    ]

    var body: some View {
        let tabs = appState.openChatTabs
        // Вся геометрия — из одной чистой функции: ширина полосы никогда не
        // превышает строку заголовка, поэтому AppKit не выбрасывает toolbar
        // item в overflow-меню (именно так полоса «исчезала»).
        let layout = TitlebarTabsLogic.carouselLayout(
            windowWidth: windowWidth, count: tabs.count, start: carouselStart)
        let selectedIndex = tabs.firstIndex { $0.id == appState.selectedSession?.id }

        HStack(spacing: 0) {
            // Закреплённая «+» в НАЧАЛЕ панели (owner directive 2026-12-03).
            Button { appState.newChatFromTitlebar() } label: {
                Image(systemName: "plus")
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .frame(width: TitlebarTabsLogic.controlsReserve, height: 24)
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(AppLocalizationKey.locNewTask))

            if layout.showsArrows {
                carouselArrow(systemName: "chevron.left", enabled: layout.canPageBack) {
                    carouselStart = max(0, layout.start - layout.pageStep)
                }
            }

            // Видимое окно карусели: ровно `visibleCount` вкладок.
            HStack(spacing: 0) {
                ForEach(layout.start..<layout.end, id: \.self) { index in
                    let tab = tabs[index]
                    let project = ChatTabStripLogic.project(
                        forDirectory: tab.directory, in: appState.workspaces)
                    TitlebarChatTabChip(
                        id: tab.id,
                        index: index,
                        openTabCount: tabs.count,
                        title: ChatTabStripLogic.displayTitle(
                            tab, liveTitle: appState.liveSession(forChatTab: tab.id)?.title),
                        project: project,
                        wizardUnfinished: appState.isWizardChat(id: tab.id),
                        isSelected: index == selectedIndex,
                        color: Self.palette[TitlebarTabsLogic.colorIndex(
                            for: project?.id ?? tab.directory, paletteCount: Self.palette.count)],
                        width: layout.tabWidth,
                        onSelect: { appState.selectChatTab(id: tab.id) },
                        onClose: { appState.closeChatTab(id: tab.id) },
                        onCloseOthers: { appState.closeOtherChatTabs(keepID: tab.id) },
                        onCloseToRight: { appState.closeTabsToTheRight(id: tab.id) },
                        onCloseAll: { appState.closeAllChatTabs() })
                        .id(tab.id)
                    Rectangle()
                        .fill(Color.mimo.border)
                        .frame(width: TitlebarTabsLogic.tabSeparatorWidth, height: 14)
                        .opacity(TitlebarTabsLogic.showsSeparator(
                            after: index, selectedIndex: selectedIndex,
                            count: tabs.count) ? 1 : 0)
                }
            }
            .frame(width: layout.viewportWidth, alignment: .leading)
            .clipped()

            if layout.showsArrows {
                carouselArrow(systemName: "chevron.right", enabled: layout.canPageForward) {
                    carouselStart = min(max(0, tabs.count - layout.visibleCount),
                                        layout.start + layout.pageStep)
                }
            }
        }
        // Фиксированная ширина полосы: ровно столько, сколько даёт строка
        // заголовка. Внутренний вьюпорт подрезан, а не расширяет окно.
        .frame(width: layout.totalWidth, height: TitlebarTabsLogic.tabHeight,
               alignment: .leading)
        .clipped()
        .onAppear { revealSelected(tabs: tabs) }
        .onChange(of: appState.selectedSession?.id) { _ in revealSelected(tabs: tabs) }
        .onChange(of: tabs.count) { newCount in
            // Вкладки закрыли/открыли: сдвиг не должен указывать за пределы.
            let updated = TitlebarTabsLogic.carouselLayout(
                windowWidth: windowWidth, count: newCount, start: carouselStart)
            carouselStart = updated.start
        }
        .onChange(of: windowWidth) { _ in
            // Окно сузили — видимых вкладок стало меньше, сдвиг зажимаем.
            let updated = TitlebarTabsLogic.carouselLayout(
                windowWidth: windowWidth, count: tabs.count, start: carouselStart)
            carouselStart = updated.start
        }
    }

    /// Доводит выбранную вкладку до видимой, сдвигая окно карусели.
    private func revealSelected(tabs: [ChatTab]) {
        guard let selected = tabs.firstIndex(where: { $0.id == appState.selectedSession?.id }) else { return }
        let layout = TitlebarTabsLogic.carouselLayout(
            windowWidth: windowWidth, count: tabs.count, start: carouselStart)
        carouselStart = TitlebarTabsLogic.carouselStartToReveal(
            selected: selected, count: tabs.count,
            limit: layout.visibleCount, currentStart: carouselStart)
    }

    /// Стрелка прокрутки карусели.
    private func carouselArrow(systemName: String, enabled: Bool,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(enabled ? Color.mimo.textSecondary : Color.mimo.textMuted)
                .frame(width: 18, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
        .disabled(!enabled)
    }
}

/// Одна вкладка чата: логотип проекта (или буква), заголовок чата, крестик.
private struct TitlebarChatTabChip: View {
    /// id чата вкладки — им закрываются «остальные» и «справа».
    let id: String
    /// Позиция вкладки в полосе: по ней считается состав меню.
    let index: Int
    /// Сколько вкладок открыто.
    let openTabCount: Int
    let title: String
    let project: Workspace?
    /// Визард проекта не окончен — на вкладке пометка.
    var wizardUnfinished = false
    let isSelected: Bool
    let color: Color
    let width: CGFloat
    let onSelect: () -> Void
    let onClose: () -> Void
    /// Закрыть все вкладки, кроме этой.
    let onCloseOthers: () -> Void
    /// Закрыть все вкладки справа от этой.
    let onCloseToRight: () -> Void
    /// Закрыть все вкладки чатов.
    let onCloseAll: () -> Void
    @State private var hovering = false
    @State private var logo: NSImage?

    var body: some View {
        let actions = TitlebarTabsLogic.contextMenuActions(
            openTabCount: openTabCount, index: index)
        return HStack(spacing: 8) {
            avatar.frame(width: 18, height: 18)

            Text(title)
                .interfaceFont(size: 13, weight: isSelected ? .semibold : .regular)
                .foregroundColor(isSelected ? Color.mimo.textPrimary : Color.mimo.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            if wizardUnfinished {
                // Пометка: визард проекта ещё не окончен.
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color.mimo.warning)
                    .help(L.t("Wizard not finished"))
                    .accessibilityLabel(L.t("Wizard not finished"))
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Color.mimo.textSecondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .opacity(hovering || isSelected ? 1 : 0)
            .help(L.t(AppLocalizationKey.locClose))
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: TitlebarTabsLogic.tabHeight)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.mimo.surfaceHover
                      : (hovering ? Color.mimo.surface.opacity(0.6) : Color.clear))
        )
        // Текущая вкладка читается не только фоном: у соседних вкладок один
        // фон сливается, поэтому выделенная получает рамку цветом бренда
        // (owner directive 2026-12-03: «выделяй более чётко текущую вкладку»).
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.mimo.brand,
                              lineWidth: TitlebarTabsLogic.selectionBorderWidth)
                .opacity(isSelected ? 1 : 0)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onSelect)
        // Меню правой кнопки — набор как у вкладок браузера (owner directive
        // 2026-12-04): перейти к чату, закрыть эту, закрыть остальные,
        // закрыть вкладки справа, закрыть все. Состав берётся из
        // `contextMenuActions` по индексу ИМЕННО этой вкладки.
        .contextMenu {
            Button {
                onSelect()
            } label: {
                Label(L.t(AppLocalizationKey.locGoToChat), systemImage: "arrow.right.circle")
            }

            Divider()

            Button {
                onClose()
            } label: {
                Label(L.t(AppLocalizationKey.locCloseTab), systemImage: "xmark")
            }
            .disabled(!actions.closeTab)

            Button {
                onCloseOthers()
            } label: {
                Label(L.t(AppLocalizationKey.locCloseOtherChatTabs), systemImage: "square.on.square")
            }
            .disabled(!actions.closeOthers)

            Button {
                onCloseToRight()
            } label: {
                Label(L.t(AppLocalizationKey.locCloseTabsToRight), systemImage: "arrow.right.to.line")
            }
            .disabled(!actions.closeToRight)

            Divider()

            Button {
                onCloseAll()
            } label: {
                Label(L.t(AppLocalizationKey.locCloseAllChatTabs), systemImage: "xmark.square")
            }
            .disabled(!actions.closeAll)
        }
        .help(project.map { "\($0.name) · \(title)" } ?? title)
        .accessibilityIdentifier("titlebar-chat-tab")
        // Логотип проекта (favicon/logo, Xcode AppIcon, dist/build, .app) —
        // та же находка, что в сайдбаре; без него — цветная буква.
        .task(id: project?.path ?? "") {
            guard let path = project?.path else { logo = nil; return }
            logo = await ProjectIconLoader.loadIcon(for: path)
        }
    }

    @ViewBuilder private var avatar: some View {
        if let logo {
            Image(nsImage: logo)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 5))
        } else if let project {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(color)
                Text(TitlebarTabsLogic.initial(of: project.name))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(Color.mimo.textMuted)
                Image(systemName: "bubble.left")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.white)
            }
        }
    }
}

/// Ставит полосу вкладок чатов в строку заголовка окна сразу за «светофором»
/// и открывает вкладку для каждого чата, который становится текущим.
/// Стиль окна (`unifiedCompact` без системной надписи) задаётся в `MyCoderApp`.
struct TitlebarTabsToolbar: ViewModifier {
    @EnvironmentObject var appState: AppState
    @State private var windowWidth: CGFloat = 1200

    /// Подмешивает полосу вкладок в строку заголовка окна.
    ///
    /// - Input: `content` — исходное содержимое окна.
    /// - Output: модифицированный вид.
    /// - What: следит за шириной окна, регистрирует вкладку при появлении окна,
    ///   смене выбранного чата и смене его названия; ставит полосу вкладок в
    ///   тулбар и красит строку заголовка в `backgroundAlt` со схемой темы.
    /// - Dependencies: `AppState` (environment), `registerChatTab`,
    ///   `NativeTitlebarTabsContent`, `Color.mimo`.
    func body(content: Content) -> some View {
        content
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { windowWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { windowWidth = $0 }
            })
            .onChange(of: appState.selectedSession?.id) { _ in
                if let session = appState.selectedSession { appState.registerChatTab(for: session) }
            }
            .onChange(of: appState.selectedSession?.title) { _ in
                if let session = appState.selectedSession { appState.registerChatTab(for: session) }
            }
            .onAppear {
                if let session = appState.selectedSession { appState.registerChatTab(for: session) }
            }
            .toolbar { tabsToolbarItem }
            // Строка заголовка в цвет темы (продолжение сайдбара): без этого
            // она берёт системный материал и остаётся тёмной в светлой теме.
            .toolbarBackground(Color.mimo.backgroundAlt, for: .windowToolbar)
            .toolbarBackground(.visible, for: .windowToolbar)
            .toolbarColorScheme(appState.appTheme.preferredColorScheme, for: .windowToolbar)
    }

    /// - Output: элемент тулбара с полосой вкладок.
    /// - What: на macOS 26 система оборачивает элементы тулбара в общую
    ///   «стеклянную» капсулу — у вкладок свой фон, капсулу отключаем.
    /// - Dependencies: `NativeTitlebarTabsContent`, `windowWidth`.
    @ToolbarContentBuilder private var tabsToolbarItem: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .navigation) {
                NativeTitlebarTabsContent(windowWidth: windowWidth)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) {
                NativeTitlebarTabsContent(windowWidth: windowWidth)
            }
        }
    }
}
