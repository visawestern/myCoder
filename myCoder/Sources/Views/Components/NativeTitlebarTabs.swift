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
    /// Закреплённая кнопка «+» в НАЧАЛЕ полосы (owner directive 2026-12-03:
    /// вкладки прокручиваются, кнопка стоит на месте).
    static let controlsReserve: CGFloat = 28
    /// Видно максимум столько вкладок, остальные уезжают в горизонтальную
    /// прокрутку — как вкладки браузера (owner directive 2026-12-03).
    static let tabsPerRowLimit: Int = 10

    /// - Input: ширина окна.
    /// - Output: полная ширина полосы вкладок от «светофора» до края.
    /// - What: вычитает только «светофор»; закреплённая «+» делит остаток
    ///   вместе с прокручиваемой частью.
    /// - Dependencies: нет.
    static func stripWidth(windowWidth: CGFloat) -> CGFloat {
        max(controlsReserve + minTabWidth, windowWidth - trafficLightsInset)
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
        let available = TitlebarTabsLogic.stripWidth(windowWidth: windowWidth)
        let viewport = TitlebarTabsLogic.tabsViewportWidth(available: available)
        let width = TitlebarTabsLogic.tabWidth(available: viewport, count: tabs.count)
        let selectedIndex = tabs.firstIndex { $0.id == appState.selectedSession?.id }
        // Видно максимум `tabsPerRowLimit` вкладок: остальные уезжают в
        // горизонтальную прокрутку (owner directive 2026-12-03).
        let visibleCount = min(tabs.count, TitlebarTabsLogic.tabsPerRowLimit)
        let scrollWidth = min(viewport, CGFloat(visibleCount) * (width + 1))

        HStack(spacing: 4) {
            // Закреплённая «+» в НАЧАЛЕ панели: прокрутка вкладок её не
            // уносит (owner directive 2026-12-03).
            Button { appState.newChatFromTitlebar() } label: {
                Image(systemName: "plus")
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(AppLocalizationKey.locNewTask))

            // Прокручиваемая часть: один ряд вкладок, активная вкладка
            // всегда доводится до видимой.
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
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
                                width: width,
                                onSelect: { appState.selectChatTab(id: tab.id) },
                                onClose: { appState.closeChatTab(id: tab.id) },
                                onCloseOthers: { appState.closeOtherChatTabs(keepID: tab.id) },
                                onCloseToRight: { appState.closeTabsToTheRight(id: tab.id) },
                                onCloseAll: { appState.closeAllChatTabs() })
                                .id(tab.id)
                            Rectangle()
                                .fill(Color.mimo.border)
                                .frame(width: 1, height: 14)
                                .opacity(TitlebarTabsLogic.showsSeparator(
                                    after: index, selectedIndex: selectedIndex,
                                    count: tabs.count) ? 1 : 0)
                        }
                    }
                    .padding(.trailing, 4)
                }
                .frame(width: scrollWidth)
                .onChange(of: appState.selectedSession?.id) { id in
                    // Активная вкладка видна даже за пределами первых 10.
                    if let id { withAnimation(.easeInOut(duration: 0.16)) { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
        .frame(height: TitlebarTabsLogic.tabHeight)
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
                .interfaceFont(size: 13)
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
