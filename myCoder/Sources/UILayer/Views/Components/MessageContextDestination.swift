import SwiftUI
import MyCoderCore

extension EnvironmentValues {
    /// Retained equatable chat rows must also update on a language-only change.
    @Entry var contextInterfaceLanguage: AppLanguage = LocalizationRuntime.currentLanguage
}

/// Each row offers at most one way into its saved context.
enum MessageContextDestination: Equatable {
    case absent, saved, request(PointRequestSnapshot)

    init(_ message: Message) {
        if message.role == .user, let receipt = message.sendInfo?.pointRequest {
            self = .request(receipt)
        } else {
            self = Self.hasSavedContext(message) ? .saved : .absent
        }
    }

    /// - Input: a message, including any unhydrated parts.
    /// - Output: whether a saved prompt or reason may be opened.
    /// - What: keep an empty lazy placeholder actionable without reading its body.
    /// - Dependencies: MessagePartContent.
    static func hasSavedContext(_ message: Message) -> Bool {
        message.contextSummary != nil || hasPrompt(message)
    }

    /// - Input: the current row.
    /// - Output: whether its part list contains a prompt slot.
    /// - What: distinguish prompt disclosure from a summary-only row.
    /// - Dependencies: MessagePartContent.
    static func hasPrompt(_ message: Message) -> Bool {
        message.parts.contains {
            if case .compiledContext = $0 { return true }
            return false
        }
    }
}

struct SavedContextButton: View {
    let open: @MainActor () -> Void
    @Environment(\.contextInterfaceLanguage) private var language

    var body: some View {
        Button(action: open) {
            Label(PointCopy.requestCard.localized(language), systemImage: "doc.text.magnifyingglass")
                .interfaceFont(size: 11, weight: .medium)
                .foregroundColor(Color.mimo.brand)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.mimo.brand.opacity(0.12), in: Capsule())
        }
        .buttonStyle(HandCursorButtonStyle())
        .accessibilityIdentifier("message.savedContext")
    }
}
