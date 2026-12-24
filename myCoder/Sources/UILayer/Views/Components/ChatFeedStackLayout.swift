import SwiftUI

/// Only the original feed stack geometry. A static builder preserves the
/// actual Group/conditional VStack/LazyVStack hierarchy and the original
/// two child builders; it does not add a custom View identity wrapper.
/// Row contents, scroll observers and ownership belong to the caller.
package enum ChatFeedStackLayout {
    /// - Input: stable stack choice, viewport height, existing two child builders.
    /// - Output: the original padded feed stack in its content coordinate space.
    /// - What: choose eager/lazy exactly as requested without changing rows,
    ///   anchors, spacing, or any viewport/scroll behavior.
    /// - Dependencies: SwiftUI, ChatScrollLogic.bottomContentPadding, ChatScrollSpace.
    @MainActor
    package static func make<Loading: View, Rows: View>(
        usesEagerStack: Bool,
        viewportHeight: CGFloat,
        @ViewBuilder loadingIndicator: () -> Loading,
        @ViewBuilder rows: () -> Rows
    ) -> some View {
        Group {
            if usesEagerStack {
                VStack(spacing: 16) {
                    loadingIndicator()
                    rows()
                }
            } else {
                LazyVStack(spacing: 16) {
                    loadingIndicator()
                    rows()
                }
            }
        }
        .padding(.top, 16)
        // Ровно 20% вьюпорта: newest-строка садится на
        // линию 80%, а followed-offset совпадает с
        // настоящим низом документа (owner directive
        // 2026-12-03). 36 pt сверх этого были багом.
        .padding(.bottom, ChatScrollLogic.bottomContentPadding(
            viewportHeight: viewportHeight))
        // Кадры строк считаются в content-пространстве:
        // они не меняются при скролле, поэтому preference
        // не дёргает вью на каждом кадре.
        .coordinateSpace(name: ChatScrollSpace.content)
    }
}
