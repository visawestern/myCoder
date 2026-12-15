import SwiftUI

/// Штатные сигналы прокрутки SwiftUI для ленты чата (macOS 26, owner
/// 2026-12-12). Отдельный модификатор с явными типами: в длинной цепочке
/// `ChatPanelView.body` замыкания этих API утяжеляли проверку типов
/// (сборка x86 упала по таймауту type-check).
package struct ChatScrollSystemSignals: ViewModifier {
    @Binding package var viewportHeight: CGFloat

    /// - Input: лента (ScrollView).
    /// - Output: та же лента с якорем старта у низа и двумя наблюдателями.
    /// - What: чат открывается у низа; высота вьюпорта берётся из геометрии
    ///   прокрутки; фаза жеста пользователя отмечается в мосте — только
    ///   она выключает следование за низом во время стрима.
    /// - Dependencies: `ChatScrollLogic.isUserDrivenPhase`, `ChatScrollBridge`.
    package func body(content: Content) -> some View {
        content
            .defaultScrollAnchor(UnitPoint.bottom, for: ScrollAnchorRole.initialOffset)
            .onScrollGeometryChange(for: CGFloat.self, of: Self.containerHeight, action: updateHeight)
            .onScrollPhaseChange(notePhase)
    }

    /// - Input: геометрия прокрутки.
    /// - Output: высота видимой области.
    /// - What: значение для `onScrollGeometryChange`.
    /// - Dependencies: нет.
    private static func containerHeight(_ geometry: ScrollGeometry) -> CGFloat {
        geometry.containerSize.height
    }

    /// - Input: старая и новая высота вьюпорта.
    /// - Output: нет.
    /// - What: пишет высоту, только если она реально изменилась.
    /// - Dependencies: `viewportHeight`.
    private func updateHeight(_ oldValue: CGFloat, _ newValue: CGFloat) {
        guard newValue > 0, abs(newValue - viewportHeight) > 0.5 else { return }
        viewportHeight = newValue
    }

    /// - Input: старая и новая фаза прокрутки.
    /// - Output: нет.
    /// - What: жест пользователя отмечается в мосте прокрутки.
    /// - Dependencies: `ChatScrollLogic`, `ChatScrollBridge`.
    private func notePhase(_ oldPhase: ScrollPhase, _ newPhase: ScrollPhase) {
        if ChatScrollLogic.isUserDrivenPhase(newPhase) {
            ChatScrollBridge.shared.noteUserScrollIntent()
        }
    }
}
