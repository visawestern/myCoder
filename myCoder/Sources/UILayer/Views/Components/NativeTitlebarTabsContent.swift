import SwiftUI
import AppKit

/// Полоса вкладок ЧАТОВ в строке заголовка окна (toolbar `unifiedCompact`).
/// Имя оставлено прежним: на него ссылается диагностика `ui.titlebar`.
@MainActor
package struct NativeTitlebarTabsContent: View {
    @EnvironmentObject package var appState: AppState
    private var sceneAccess = WorkspaceTitlebarSceneAccess()
    package let windowWidth: CGFloat
    /// Сдвиг карусели: индекс первой видимой вкладки.
    @State private var carouselStart = 0

    /// - Input: the existing window width for the titlebar strip.
    /// - Output: the same passive visual content.
    /// - What: initializes only the displayed geometry; owner comes from the environment.
    /// - Dependencies: none.
    package init(windowWidth: CGFloat) {
        self.windowWidth = windowWidth
    }

    package static let palette: [Color] = [
        Color(red: 0.16, green: 0.55, blue: 0.62),
        Color(red: 0.70, green: 0.38, blue: 0.24),
        Color(red: 0.34, green: 0.36, blue: 0.78),
        Color(red: 0.24, green: 0.58, blue: 0.36),
        Color(red: 0.62, green: 0.30, blue: 0.56),
        Color(red: 0.45, green: 0.47, blue: 0.52)
    ]

    @ViewBuilder
    package var body: some View {
        if sceneAccess.canPresent { tabStrip }
    }

    @ViewBuilder
    private var tabStrip: some View {
        let tabs = appState.openChatTabs
        let receipt = sceneAccess.capture()
        // Вся геометрия — из одной чистой функции: ширина полосы никогда не
        // превышает строку заголовка, поэтому AppKit не выбрасывает toolbar
        // item в overflow-меню (именно так полоса «исчезала»).
        let layout = TitlebarTabsLogic.carouselLayout(
            windowWidth: windowWidth, count: tabs.count, start: carouselStart)
        let selectedIndex = tabs.firstIndex { $0.id == appState.selectedSession?.id }

        HStack(spacing: 0) {
            // Закреплённая «+» в НАЧАЛЕ панели (owner directive 2026-12-03).
            Button {
                guard sceneAccess.isCurrent(receipt) else { return }
                appState.newChatFromTitlebar()
            } label: {
                Image(systemName: "plus")
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .frame(width: TitlebarTabsLogic.controlsReserve, height: 24)
            .buttonStyle(HandCursorButtonStyle())
            .disabled(receipt == nil)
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
                        tab: tab,
                        actions: TitlebarTabsLogic.contextMenuActions(tabs: tabs, index: index),
                        canReopenClosed: !appState.recentlyClosedChatTabs.isEmpty,
                        title: ChatTabStripLogic.displayTitle(
                            tab, liveTitle: appState.liveSession(forChatTab: tab.id)?.title),
                        project: project,
                        wizardUnfinished: appState.isWizardChat(id: tab.id),
                        isSelected: index == selectedIndex,
                        color: Self.palette[TitlebarTabsLogic.colorIndex(
                            for: project?.id ?? tab.directory, paletteCount: Self.palette.count)],
                        width: layout.tabWidth)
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
        .onChange(of: appState.selectedSession?.id) { _, _ in revealSelected(tabs: tabs) }
        .onChange(of: tabs.count) { _, newCount in
            // Вкладки закрыли/открыли: сдвиг не должен указывать за пределы.
            let updated = TitlebarTabsLogic.carouselLayout(
                windowWidth: windowWidth, count: newCount, start: carouselStart)
            carouselStart = updated.start
        }
        .onChange(of: windowWidth) { _, _ in
            // Окно сузили — видимых вкладок стало меньше, сдвиг зажимаем.
            let updated = TitlebarTabsLogic.carouselLayout(
                windowWidth: windowWidth, count: tabs.count, start: carouselStart)
            carouselStart = updated.start
        }
    }

    /// Доводит выбранную вкладку до видимой, сдвигая окно карусели.
    /// - Input: `tabs` — [ChatTab]
    /// - Output: нет
    /// - What: Доводит выбранную вкладку до видимой, сдвигая окно карусели.
    /// - Dependencies: `ChatTab`, `TitlebarTabsLogic.carouselLayout`, `TitlebarTabsLogic.carouselStartToReveal`
    private func revealSelected(tabs: [ChatTab]) {
        guard sceneAccess.canPresent, let selected = tabs.firstIndex(where: { $0.id == appState.selectedSession?.id }) else { return }
        let layout = TitlebarTabsLogic.carouselLayout(
            windowWidth: windowWidth, count: tabs.count, start: carouselStart)
        carouselStart = TitlebarTabsLogic.carouselStartToReveal(
            selected: selected, count: tabs.count,
            limit: layout.visibleCount, currentStart: carouselStart)
    }

    /// Стрелка прокрутки карусели.
    /// - Input: `systemName` — String, `enabled` — Bool, `action` — @escaping () -> Void
    /// - Output: some View
    /// - What: Стрелка прокрутки карусели.
    /// - Dependencies: `View`, `Button`, `Image`, `Color.mimo`, `Rectangle`, `HandCursorButtonStyle`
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

