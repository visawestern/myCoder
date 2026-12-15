import SwiftUI

/// "Back to parent chat" breadcrumb shown above the composer while a
/// sub-agent chat is open. Kept as its own view so the chat panel file stays
/// within the module size budget.
package struct SubagentParentBreadcrumb: View {
    package let parent: ChatSession
    package let onOpenParent: () -> Void

    package var body: some View {
        Button(action: onOpenParent) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left")
                    .interfaceFont(size: 9, weight: .semibold)
                Text(parent.title)
                    .interfaceFont(size: 11)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .foregroundColor(Color.mimo.textSecondary)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(Color.mimo.surfaceHover)
            .cornerRadius(6)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t(AppLocalizationKey.subagentBackToParent))
        .accessibilityLabel(L.t(AppLocalizationKey.subagentBackToParent))
    }
}
