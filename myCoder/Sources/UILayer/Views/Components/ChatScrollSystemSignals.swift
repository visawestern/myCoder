import SwiftUI

/// Штатные сигналы прокрутки SwiftUI для ленты чата (macOS 26, owner
/// 2026-12-12). Отдельный модификатор с явными типами: в длинной цепочке
/// `ChatPanelView.body` замыкания этих API утяжеляли проверку типов
/// (сборка x86 упала по таймауту type-check).
package struct ChatScrollSystemSignals: ViewModifier {
    @Binding package var viewportHeight: CGFloat
    @Environment(\.displayScale) private var displayScale
    private let bridge: ChatScrollBridge?
    private let allowsInitialTailPlacement: Bool
    private let onUserScroll: (() -> Void)?
    private let onUserScrollSettled: (() -> Void)?
    @State private var consumedInitialAnchor: Bool

    package init(viewportHeight: Binding<CGFloat>, allowsInitialTailPlacement: Bool = true,
                 presentation: ChatScrollPresentationCallbacks? = nil,
                 priorNativeTailEligible: Bool = true, onUserScroll: (() -> Void)? = nil,
                 onUserScrollSettled: (() -> Void)? = nil) {
        self.bridge = presentation == nil ? .shared : presentation?.signalBridge
        _viewportHeight = viewportHeight
        self.allowsInitialTailPlacement = allowsInitialTailPlacement
        self.onUserScroll = onUserScroll
        self.onUserScrollSettled = onUserScrollSettled
        // Consult the previous native visit only when this modifier mounts.
        // Repeated body evaluation must not re-arm a consumed initial role.
        _consumedInitialAnchor = State(initialValue: !allowsInitialTailPlacement || !priorNativeTailEligible)
    }

    /// - Input: лента (ScrollView).
    /// - Output: лента с одноразовым начальным якорем и сигналами геометрии.
    /// - What: чат открывается у низа; высота вьюпорта берётся из геометрии
    ///   прокрутки; фаза жеста пользователя отмечается в мосте — только
    ///   она выключает следование за низом во время стрима.
    /// - Dependencies: `ChatScrollLogic.isUserDrivenPhase`, `ChatScrollBridge`.
    package func body(content: Content) -> some View {
        // The bottom anchor is for opening only. Retaining it allows native
        // layout to pull a reader down on late growth before the physical-pixel
        // guard runs. Once consumed or cancelled it must never re-arm on growth.
        let backingScale = displayScale
        return content
            .defaultScrollAnchor(
                allowsInitialTailPlacement && !consumedInitialAnchor ? .bottom : nil,
                for: .initialOffset)
            .onScrollGeometryChange(for: CGFloat.self, of: Self.containerHeight, action: updateHeight)
            .onScrollGeometryChange(for: Bool.self, of: { geometry in
                Self.isInitialTailGeometry(geometry, backingScale: backingScale)
            }, action: { _, atTail in
                if atTail && !consumedInitialAnchor { consumedInitialAnchor = true }
            })
            .onChange(of: allowsInitialTailPlacement) { _, allowed in
                if !allowed && !consumedInitialAnchor { consumedInitialAnchor = true }
            }
            .onScrollPhaseChange(notePhase)
    }

    /// - Input: локальная геометрия ScrollView и физический масштаб.
    /// - Output: получен нижний offset после раскладки в пределах ошибки <1 пикселя.
    /// - What: одной и той же границей проверяет начальный якорь и live follow.
    /// - Dependencies: ScrollGeometry, ChatScrollLogic.isAtPhysicalBottom.
    private static func isInitialTailGeometry(_ geometry: ScrollGeometry, backingScale: CGFloat) -> Bool {
        let height = geometry.containerSize.height
        let content = geometry.contentSize.height
        let offset = geometry.contentOffset.y
        let top = geometry.contentInsets.top
        let bottom = geometry.contentInsets.bottom
        guard height.isFinite, content.isFinite, offset.isFinite,
              top.isFinite, bottom.isFinite, height > 0, content > 0 else { return false }
        let maxOffset = max(-top, content - height + bottom)
        return ChatScrollLogic.isAtPhysicalBottom(
            offsetY: offset, maxOffsetY: maxOffset, backingScale: backingScale)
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
            if !consumedInitialAnchor { consumedInitialAnchor = true }
            onUserScroll?()
            bridge?.noteUserScrollIntent()
        } else if Self.shouldNotifyUserScrollSettled(from: oldPhase, to: newPhase) {
            onUserScrollSettled?()
        }
    }

    /// - Input: old and new SwiftUI scroll phases. - Output: one genuine user-settle edge.
    /// - What: ignores programmatic animation and repeated idle; never notes a second input.
    /// - Dependencies: ChatScrollLogic.isUserDrivenPhase.
    package static func shouldNotifyUserScrollSettled(from oldPhase: ScrollPhase, to newPhase: ScrollPhase) -> Bool {
        newPhase == .idle && ChatScrollLogic.isUserDrivenPhase(oldPhase)
    }
}
