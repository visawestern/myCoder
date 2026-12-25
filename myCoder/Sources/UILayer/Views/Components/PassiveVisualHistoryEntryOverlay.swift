import SwiftUI
import MyCoderCore

/// Keeps the ordinary chat's scroll viewport independent of whether a local
/// saved-history preview is available. MessageRow reserves 16pt at both
/// horizontal edges; this compact control stays wholly in that gutter.
/// Never turn this overlay into a VStack sibling or a safe-area inset:
/// a changing viewport height could move a user reading older rows.
@MainActor
package struct PassiveVisualHistoryEntryOverlay: ViewModifier {
    package let isAvailable: Bool
    package let language: AppLanguage
    package let onOpen: () -> Void

    package init(isAvailable: Bool, language: AppLanguage, onOpen: @escaping () -> Void) {
        self.isAvailable = isAvailable
        self.language = language
        self.onOpen = onOpen
    }

    /// - Input: the existing scroll reader/content and current eligibility.
    /// - Output: the same laid-out viewport with a compact optional control.
    /// - What: does not participate in parent layout, does not add a
    ///   scroll anchor, and never installs a full-width hit-test region.
    /// - Dependencies: explicit scene-local history action and labels.
    package func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            if isAvailable {
                let title = PassiveVisualHistoryLabels.text(.title, language: language)
                Button(action: onOpen) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 12))
                        .frame(width: 16, height: 22)
                }
                .buttonStyle(.plain)
                .help(title)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityIdentifier("openPassiveSavedHistory")
                .padding(.top, 4)
            }
        }
    }
}
