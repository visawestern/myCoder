import SwiftUI

/// Делает мини-окно браузера перетаскиваемым в пределах чата.
///
/// Смещение хранится от исходного угла (правый нижний) и запоминается между
/// запусками; при уменьшении чата окно возвращается внутрь границ.
/// Клик без движения по-прежнему раскрывает браузер (тап в самом окне).
package struct MovableBrowserMinimap: ViewModifier {
    /// Размер области чата, в которой окно может двигаться.
    package let area: CGSize

    package init(area: CGSize) {
        self.area = area
    }

    @AppStorage("mycoder.webBrowserMiniOffsetX") private var savedX: Double = 0
    @AppStorage("mycoder.webBrowserMiniOffsetY") private var savedY: Double = 0
    @State private var dragTranslation: CGSize = .zero
    @State private var panelSize: CGSize = .zero

    /// Сдвигает окно на сохранённое смещение плюс текущее перетаскивание.
    ///
    /// - Input: `content` — мини-окно, уже прижатое к правому нижнему углу.
    /// - Output: окно со смещением и жестом перетаскивания.
    /// - What: меряет фактический размер окна (с заголовком), ограничивает
    ///   смещение через `BrowserPanelLayoutLogic.clampedMiniOffset`; по
    ///   окончании жеста сохраняет уже ограниченное значение.
    /// - Dependencies: `BrowserPanelLayoutLogic`, `UserDefaults` (`@AppStorage`).
    package func body(content: Content) -> some View {
        let offset = currentOffset(adding: dragTranslation)
        return content
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { panelSize = proxy.size }
                    .onChange(of: proxy.size) { _, newValue in panelSize = newValue }
            })
            .offset(offset)
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { dragTranslation = $0.translation }
                    .onEnded { value in
                        let final = currentOffset(adding: value.translation)
                        savedX = final.width
                        savedY = final.height
                        dragTranslation = .zero
                    }
            )
    }

    /// - Input: `translation` — текущий сдвиг жеста.
    /// - Output: итоговое смещение окна внутри чата.
    /// - Dependencies: `BrowserPanelLayoutLogic.clampedMiniOffset`.
    /// - What: складывает сохранённый сдвиг с жестом и зажимает результат в панель.
    private func currentOffset(adding translation: CGSize) -> CGSize {
        BrowserPanelLayoutLogic.clampedMiniOffset(
            CGSize(width: savedX + translation.width, height: savedY + translation.height),
            panel: panelSize, area: area)
    }
}

extension View {
    /// Позволяет перетаскивать мини-окно браузера внутри области `area`.
    /// - Input: `area` — CGSize
    /// - Output: some View
    /// - What: Позволяет перетаскивать мини-окно браузера внутри области `area`.
    /// - Dependencies: `CGSize`, `View`, `MovableBrowserMinimap`
    package func movableBrowserMinimap(in area: CGSize) -> some View {
        modifier(MovableBrowserMinimap(area: area))
    }
}
