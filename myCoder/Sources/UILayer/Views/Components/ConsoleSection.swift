import SwiftUI

/// Правая панель «Консоль»: живая консоль генерации открытого чата —
/// те же строки, что раньше жили в модальном Generation log (owner
/// 2026-12-15: консоль сайдбаром справа рядом с проектами, а не окном
/// поверх чата). Фильтр по подстроке, очистка только своего чата,
/// автопрокрутка к newest строке.
package struct ConsoleSection: View {
    @EnvironmentObject package var appState: AppState
    /// Свёрнутость секции и клик по её заголовку.
    package let spoiler: RightPanelSpoilerBinding
    @ObservedObject private var store = GenerationLogStore.shared
    @State private var filterText = ""

    private var sessionID: String { appState.selectedSession?.id ?? "" }

    private var allEntries: [GenerationLogEntry] {
        store.entries(sessionID: sessionID)
    }

    private var visibleEntries: [GenerationLogEntry] {
        GenerationLogLogic.filtered(allEntries, query: filterText)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RightPanelSpoilerHeader(
                section: .console,
                title: L.t("Generation log"),
                icon: "sparkle",
                tint: Color.mimo.brand,
                isCollapsed: spoiler.isCollapsed(.console),
                count: allEntries.count,
                onToggle: { spoiler.toggle(.console) }
            ) {
                // Очистка только своего чата (как в бывшем модальном логе).
                Button(action: { store.clear(sessionID: sessionID) }) {
                    Image(systemName: "trash")
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t("Clear"))
                .disabled(allEntries.isEmpty)
            }

            RightPanelSpoilerBody(isCollapsed: spoiler.isCollapsed(.console)) {
                consoleBody
            }
        }
        .padding(RightPanelLayout.sectionInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: appState.selectedSession?.id) { _, _ in
            filterText = ""
        }
        // Кнопка консоли (топбар/спарк у «Генерация») раскрывает секцию,
        // не трогая проекты: панель остаётся открытой как есть.
        .onChange(of: appState.revealConsoleRequests) { _, _ in revealIfCollapsed() }
        .onAppear { if appState.revealConsoleRequests > 0 { revealIfCollapsed() } }
    }

    /// Развернуть секцию консоли по запросу кнопки.
    ///
    /// - Input: нет входов.
    /// - Output: нет.
    /// - What: если секция свёрнута — тогглит её через binding панели.
    /// - Dependencies: `RightPanelSpoilerBinding`.
    private func revealIfCollapsed() {
        if spoiler.isCollapsed(.console) { spoiler.toggle(.console) }
    }

    private var consoleBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L.t("Filter…"), text: $filterText)
                .textFieldStyle(.roundedBorder)
                .interfaceFont(size: 12, design: .monospaced)

            if visibleEntries.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .foregroundColor(Color.mimo.textMuted)
                    Text(L.t("No events"))
                        .interfaceFont(size: 12)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 12)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(visibleEntries) { entry in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(GenerationLogLogic.stamp(entry.date))
                                        .interfaceFont(size: 10, design: .monospaced)
                                        .foregroundColor(Color.mimo.textMuted)
                                        .lineLimit(1)
                                    Text(entry.displayText)
                                        .interfaceFont(size: 11, design: .monospaced)
                                        .foregroundColor(Color.mimo.textPrimary)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .id(entry.id)
                            }
                        }
                        .padding(8)
                    }
                    .frame(height: 240)
                    .background(Color.mimo.backgroundAlt)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .onAppear { scrollToLatest(proxy) }
                    .onChange(of: visibleEntries.count) { _, _ in scrollToLatest(proxy) }
                }
            }
        }
    }

    /// Подкрутить консоль к newest строке (живой хвост генерации).
    ///
    /// - Input: `proxy` — прокси скролла списка.
    /// - Output: none.
    /// - What: scrollTo последнего видимого id без анимации — новые строки
    ///   не должны дёргать список, пока модель стримит.
    /// - Dependencies: нет.
    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        guard let last = visibleEntries.last else { return }
        proxy.scrollTo(last.id, anchor: .bottom)
    }
}
