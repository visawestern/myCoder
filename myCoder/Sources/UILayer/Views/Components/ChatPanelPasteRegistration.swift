import SwiftUI

/// Keeps a composer registered only while its own panel is mounted.
@MainActor
package struct ChatPanelPasteRegistration: ViewModifier {
    private let coordinator: ChatPasteCoordinator
    private let store: MessageAttachmentStore
    private let insertText: (String) -> Void

    /// - Input: this composer, its owner coordinator, and its text insertion callback.
    /// - Output: the panel's paste registration lifecycle.
    /// - What: pairs a registration with the identity of the store that may release it.
    /// - Dependencies: ChatPasteCoordinator.
    package init(coordinator: ChatPasteCoordinator, store: MessageAttachmentStore,
                 insertText: @escaping (String) -> Void) {
        self.coordinator = coordinator
        self.store = store
        self.insertText = insertText
    }

    /// - Input: the chat panel being mounted or removed.
    /// - Output: the same panel with a matched registration lifecycle.
    /// - What: relinquishes only this store; an older removed panel cannot detach its replacement.
    /// - Dependencies: SwiftUI lifecycle, ChatPasteCoordinator.unregister.
    package func body(content: Content) -> some View {
        content
            .onAppear { coordinator.register(store: store, onInsertText: insertText) }
            .onDisappear { coordinator.unregister(store: store) }
    }
}
