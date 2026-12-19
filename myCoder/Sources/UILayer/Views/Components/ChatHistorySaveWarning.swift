import SwiftUI

/// Inline, non-blocking notice. Do not show database internals or retry a model turn.
package struct ChatHistorySaveWarning: View {
    package let isVisible: Bool

    package init(isVisible: Bool) { self.isVisible = isVisible }

    package var body: some View {
        if isVisible {
            Label(L.t("Some message changes were not saved. Copy important text before closing the chat."),
                  systemImage: "exclamationmark.triangle.fill")
                .interfaceFont(size: 12)
                .foregroundStyle(Color.mimo.warning)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .accessibilityIdentifier("chatHistorySaveWarning")
        }
    }
}
