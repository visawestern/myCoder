import SwiftUI

/// Floating vertical navigator for the user's own messages.
///
/// It renders the SESSION-WIDE index (`UserMessageIndexEntry`), not the loaded
/// history page: every question the user ever asked gets a number, even when
/// its page is not in memory. The list is lazy and scrollable, so a chat with
/// thousands of messages still opens instantly. Selecting a number asks the
/// chat to load the target window and jump to it without animation.
///
/// Input: ordered entries, the active message id, and a selection callback.
/// Output: the numbered list + up/down step buttons.
/// Dependencies: `UserMessageNavigatorLogic` for preview/step rules.
package struct UserMessageNavigator: View {
    package let entries: [UserMessageIndexEntry]
    package let currentMessageID: String?
    package let onSelect: (String) -> Void

    @State private var hoveredID: String?
    /// Выбор курсора, двигаемый стрелками вверх/вниз. Стрелки ПРОКРУЧИВАЮТ
    /// пагинатор к выбранному кружку и подсвечивают его, но НЕ прыгают по
    /// чату: переход — только по явному клику по кружку (owner 2026-12-08).
    /// `nil` — курсор следует за текущим сообщением чата.
    @State private var paging = UserMessageNavigatorPaging()
    /// While the pointer is over the list the user is scrolling it manually;
    /// auto-centering would fight that gesture and look like the list is
    /// "rushing". Centering resumes when the pointer leaves.
    @State private var isHoveringList = false
    /// Debounce for highlight-driven centering. Scrolling the chat changes the
    /// active message many times per second; centering on every change made
    /// the navigator jump around.
    @State private var centerTask: Task<Void, Never>?

    /// Индекс, вокруг которого строится окно и от которого шагают стрелки:
    /// явный курсор пользователя либо текущее сообщение чата.
    private var effectiveIndex: Int? {
        paging.effectiveIndex(entries: entries, currentID: currentMessageID)
    }

    package var body: some View {
        if !entries.isEmpty {
            ScrollViewReader { scrollProxy in
            VStack(spacing: 0) {
                stepButton(icon: "chevron.up",
                           enabled: effectiveIndex != nil && effectiveIndex != 0) {
                    moveCursor(direction: .up, using: scrollProxy)
                }
                .accessibilityLabel(L.t("Previous message"))
                .padding(.bottom, UserMessageNavigatorMetrics.stepGap)
                navigatorList(scrollProxy: scrollProxy)
                stepButton(icon: "chevron.down",
                           enabled: effectiveIndex != nil && effectiveIndex != entries.count - 1) {
                    moveCursor(direction: .down, using: scrollProxy)
                }
                .accessibilityLabel(L.t("Next message"))
                .padding(.top, UserMessageNavigatorMetrics.stepGap)
                }
            }
            .frame(width: UserMessageNavigatorMetrics.width)
            .frame(maxHeight: 320)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.mimo.surface.opacity(0.72))
                    .shadow(color: .black.opacity(0.18), radius: 8, x: 0, y: 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.mimo.border.opacity(0.55), lineWidth: 0.5)
            )
            .overlayPreferenceValue(UserMessageNavigatorAnchors.self) { anchors in
                GeometryReader { proxy in
                    if let hoveredID,
                       let entry = entries.first(where: { $0.id == hoveredID }),
                       let anchor = anchors[hoveredID] {
                        let rect = proxy[anchor]
                        tooltip(for: entry)
                            .position(
                                x: rect.minX - 118,
                                y: min(max(rect.midY, 32), proxy.size.height - 32)
                            )
                    }
                }
                .allowsHitTesting(false)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L.t("Your messages"))
        }
    }

    /// Оконный список кружков со скролл-машинерией. Вынесен из `body`:
    /// цельное выражение тела пагинатора не влезало в типчекер SwiftUI.
    ///
    /// - Input: `scrollProxy` — прокси списка навигатора.
    /// - Output: представление оконного списка с центровкой и хуверами.
    /// - What: рендерит окно вокруг эффективного индекса с прозрачными вставками.
    /// - Dependencies: `UserMessageNavigatorLogic`, `scheduleCenter`.
    private func navigatorList(scrollProxy: ScrollViewProxy) -> some View {
                    ScrollView(.vertical, showsIndicators: false) {
                        // Оконный список: рендерим только записи вокруг активной
                        // (см. UserMessageNavigatorLogic.windowRange). Активная
                        // запись СУЩЕСТВУЕТ в дереве всегда, поэтому
                        // `scrollTo(id, anchor: .center)` центрирует её
                        // гарантированно — в отличие от LazyVStack, где
                        // далёкие id не материализуются и следование молча
                        // не работало. Пропущенные записи заменяются
                        // прозрачными вставками нужной высоты.
                        VStack(spacing: 5) {
                            Color.clear
                                .frame(height: UserMessageNavigatorLogic.topInsetHeight(
                                    windowStart: window.lowerBound
                                ))
                            ForEach(windowEntries) { entry in
                                navigatorButton(entry: entry)
                            }
                            Color.clear
                                .frame(height: UserMessageNavigatorLogic.bottomInsetHeight(
                                    windowEnd: window.upperBound,
                                    total: entries.count
                                ))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .onHover { hovering in
                        isHoveringList = hovering
                        if !hovering {
                            scheduleCenter(using: scrollProxy)
                        }
                    }
                    // Держим текущий номер по центру списка навигатора:
                    // активная запись всегда в окне, поэтому scrollTo находит её.
                    .onChange(of: currentMessageID) { _, newID in
                        // Ручной скролл чата сбрасывает курсор выбора: дальше
                        // пагинатор снова следует за текущим сообщением.
                        if let selected = paging.cursorID, selected != newID {
                            paging.follow(newID)
                        }
                        scheduleCenter(using: scrollProxy)
                    }
                    .onChange(of: entries.first?.id) { _, _ in
                        // Новый чат — курсор прежнего чата недействителен.
                        paging = UserMessageNavigatorPaging()
                    }
                    .onAppear {
                        scheduleCenter(using: scrollProxy)
                    }
    }

    /// Записи, которые реально рендерится: окно вокруг активного индекса.
    private var window: Range<Int> {
        paging.window(entries: entries, currentID: currentMessageID)
    }

    private var windowEntries: [UserMessageIndexEntry] {
        guard !window.isEmpty else { return [] }
        return Array(entries[window])
    }

    /// Debounced, non-animated centering of the active number.
    ///
    /// - Input: `proxy` — прокси списка навигатора.
    /// - Output: нет (планирует центровку курсора/текущего номера).
    /// - What: отменяет прошлую задачу и после паузы центрирует запись.
    /// - Dependencies: нет.
    private func scheduleCenter(using proxy: ScrollViewProxy) {
        centerTask?.cancel()
        guard let id = paging.cursorID ?? currentMessageID, !isHoveringList else { return }
        centerTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled, !isHoveringList else { return }
            // The window rebuild happens on the next layout pass; scrollTo on
            // the next runloop tick sees the active entry in the tree.
            DispatchQueue.main.async {
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    /// Двигает курсор выбора на одну запись и прокручивает список пагинатора
    /// к ней. Чат при этом НЕ прыгает: переход — только по клику по кружку.
    ///
    /// - Parameter direction: направление шага курсора.
    /// - Parameter proxy: scroll proxy списка навигатора.
    /// - Input: `direction` — UserMessageNavigatorLogic.NavigatorDirection, `proxy` — ScrollViewProxy
    /// - Output: нет
    /// - What: Двигает курсор выбора на одну запись и прокручивает список пагинатора к ней. Чат при этом НЕ прыгает: переход — только по клику по кружку.
    /// - Dependencies: `UserMessageNavigatorLogic`, `NavigatorDirection`, `ScrollViewProxy`, `UserMessageNavigatorLogic.steppedIndex`, `DispatchQueue.main`
    private func moveCursor(direction: UserMessageNavigatorLogic.NavigatorDirection,
                            using proxy: ScrollViewProxy) {
        guard let id = paging.step(direction, entries: entries, currentID: currentMessageID) else { return }
        // Окно перестраивается вокруг курсора следующим проходом раскладки —
        // ждём, как `scheduleCenter`, иначе целевой записи ещё нет в дереве.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    /// - Input: иконка, доступность, обработчик.
    /// - Output: кнопка шага навигации.
    /// - What: рисует иконку и гасит цвет при disabled.
    /// - Dependencies: `Color.mimo`.
    private func stepButton(icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .interfaceFont(size: UserMessageNavigatorMetrics.stepFontSize, weight: .semibold)
                .foregroundColor(enabled ? Color.mimo.textSecondary : Color.mimo.textMuted.opacity(0.5))
                .frame(width: UserMessageNavigatorMetrics.stepSize.width,
                       height: UserMessageNavigatorMetrics.stepSize.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
        .disabled(!enabled)
    }

    /// - Input: `entry`.
    /// - Output: кнопка перехода к сообщению.
    /// - What: ставит курсор на entry и по нажатию скроллит к нему.
    /// - Dependencies: `UserMessageIndexEntry`, `cursorID`, `currentMessageID`.
    private func navigatorButton(entry: UserMessageIndexEntry) -> some View {
        let isCurrent = entry.id == currentMessageID
        let isCursor = paging.cursorID == entry.id && !isCurrent
        return Button {
            let selection = paging.select(entry.id)
            selection.dispatch(to: onSelect)
        } label: {
            navigatorLabel(entry: entry, isCurrent: isCurrent, isCursor: isCursor)
        }
        .buttonStyle(HandCursorButtonStyle())
        .onHover { hovering in
            if hovering {
                hoveredID = entry.id
            } else if hoveredID == entry.id {
                hoveredID = nil
            }
        }
        .anchorPreference(
            key: UserMessageNavigatorAnchors.self,
            value: .bounds
        ) { [entry.id: $0] }
        .accessibilityLabel(L.t("Your message %d", entry.ordinal))
        .accessibilityValue("\(entry.preview)\n\(recordedTimeLabel(for: entry))")
    }

    /// Кружок номера: тело вынесено отдельно, иначе типчекер SwiftUI
    /// не справляется с вложенными тернарниками и двумя overlay в одном выражении.
    /// - Input: `entry` — UserMessageIndexEntry, `isCurrent` — Bool, `isCursor` — Bool
    /// - Output: some View
    /// - What: Кружок номера: тело вынесено отдельно, иначе типчекер SwiftUI не справляется с вложенными тернарниками и двумя overlay в одном выражении.
    /// - Dependencies: `UserMessageIndexEntry`, `View`, `Color`, `Color.white`, `Color.mimo`, `Text`
    private func navigatorLabel(entry: UserMessageIndexEntry, isCurrent: Bool, isCursor: Bool) -> some View {
        let isHovered = hoveredID == entry.id
        let foreground: Color = isCurrent
            ? Color.white
            : (isCursor || isHovered ? Color.mimo.textPrimary : Color.mimo.textSecondary)
        let fill: Color = isCurrent
            ? Color.mimo.brand
            : (isHovered ? Color.mimo.brand.opacity(0.35) : Color.mimo.surface.opacity(0.9))
        return Text("\(entry.ordinal)")
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .foregroundColor(foreground)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: UserMessageNavigatorMetrics.dotSize, height: UserMessageNavigatorMetrics.dotSize)
            .background(Circle().fill(fill))
            .overlay(
                Circle().stroke(
                    isCurrent ? Color.mimo.brand : Color.mimo.border.opacity(0.65),
                    lineWidth: isCurrent ? 1.5 : 0.5
                )
            )
            .overlay(
                Circle().strokeBorder(
                    Color.mimo.brand.opacity(isCursor ? 0.9 : 0),
                    style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])
                )
            )
            .shadow(
                color: isCurrent ? Color.mimo.brand.opacity(0.55) : .clear,
                radius: isCurrent ? 5 : 0
            )
            .contentShape(Circle())
    }

    /// - Input: the visible navigator entry.
    /// - Output: a label based only on the stored session index date.
    /// - What: distinguishes the database value from an unknown time.
    /// - Dependencies: UserMessageIndexEntry.recordedAtUTC, L.
    private func recordedTimeLabel(for entry: UserMessageIndexEntry) -> String {
        guard let utc = entry.recordedAtUTC else { return L.t("Database time unknown") }
        return "\(L.t("Recorded in database (UTC)")): \(utc)"
    }

    /// - Input: `entry`.
    /// - Output: подсказка с датой записи в базе и превью сообщения.
    /// - What: ограничивает превью четырьмя строками, не меняя размеры строки чата.
    /// - Dependencies: `UserMessageIndexEntry`.
    private func tooltip(for entry: UserMessageIndexEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: recordedTimeLabel(for: entry))
                .font(.system(size: 9))
                .foregroundColor(Color.mimo.textSecondary)
            Text(entry.preview)
                .font(.system(size: 10))
                .foregroundColor(Color.mimo.textPrimary)
                .lineLimit(4)
                .multilineTextAlignment(.leading)
        }
            .frame(width: 220, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.mimo.surface)
                    .shadow(color: .black.opacity(0.28), radius: 10, x: 0, y: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(Color.mimo.border.opacity(0.7), lineWidth: 0.5)
            )
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct UserMessageNavigatorAnchors: PreferenceKey {
    package static let defaultValue: [String: Anchor<CGRect>] = [:]

    /// - Input: `value`; `nextValue`.
    /// - Output: нет (мержит в value).
    /// - What: объединяет якоря, новые побеждают.
    /// - Dependencies: нет.
    package static func reduce(value: inout [String: Anchor<CGRect>],
                       nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}
