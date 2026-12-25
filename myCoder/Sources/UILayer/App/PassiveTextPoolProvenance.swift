import Foundation
import SwiftUI
import MyCoderServices

/// Passive chat/root metadata captured synchronously with the immutable feed.
/// A lazy row whose live inputs no longer match may not acquire a receipt.
package struct PassiveChatDisplayCapture: Equatable, Sendable {
    package let chatID: String?
    package let projectRoot: String

    package init(chatID: String?, projectRoot: String) {
        self.chatID = chatID
        self.projectRoot = projectRoot
    }

    /// - Input: current live display inputs at the lazy row construction point.
    /// - Output: the captured chat ID only if both inputs still match.
    /// - What: fail closed rather than attaching old row data to a new chat/root.
    /// - Dependencies: String equality.
    package func confirmedChatID(chatID: String?, projectRoot: String) -> String? {
        guard self.chatID == chatID, self.projectRoot == projectRoot else { return nil }
        return self.chatID
    }
}

/// Provenance for a reconstructible detached text layout. A row ID is not
/// evidence of a completed turn, physical visibility or a release permission.
package struct PassiveTextPoolRowReceipt: Equatable, Sendable {
    package let display: ChatTurnDisplayPolicy.Owner
    package let messageID: String

    package init(display: ChatTurnDisplayPolicy.Owner, messageID: String) {
        self.display = display
        self.messageID = messageID
    }
}

private struct PassiveChatDisplayOwnerKey: EnvironmentKey {
    static let defaultValue: ChatTurnDisplayPolicy.Owner? = nil
}

private struct PassiveTextPoolRowReceiptKey: EnvironmentKey {
    static let defaultValue: PassiveTextPoolRowReceipt? = nil
}

extension EnvironmentValues {
    package var passiveChatDisplayOwner: ChatTurnDisplayPolicy.Owner? {
        get { self[PassiveChatDisplayOwnerKey.self] }
        set { self[PassiveChatDisplayOwnerKey.self] = newValue }
    }

    package var passiveTextPoolRowReceipt: PassiveTextPoolRowReceipt? {
        get { self[PassiveTextPoolRowReceiptKey.self] }
        set { self[PassiveTextPoolRowReceiptKey.self] = newValue }
    }
}

/// One passive feed identity, independent of action/export identifiers.
/// A stale transition frame receives no owner. The modifier changes no
/// layout or SwiftUI identity and issues no scrolling or navigation command.
@MainActor
package struct PassiveChatDisplayScope: ViewModifier {
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    private let chatID: String?
    private let projectRoot: String
    @State private var stamp: Stamp?

    private struct Descriptor: Equatable {
        let sceneID: UUID?
        let chatID: String?
        let projectRoot: String
    }

    private struct Stamp {
        let descriptor: Descriptor
        let owner: ChatTurnDisplayPolicy.Owner
    }

    /// - Input: already-displayed chat identity and project root metadata.
    /// - Output: a passive generation scope; no state or data source is changed.
    /// - What: records display rebinds independently of active application actions.
    /// - Dependencies: none.
    package init(chatID: String?, projectRoot: String) {
        self.chatID = chatID
        self.projectRoot = projectRoot
    }

    /// - Input: existing feed view and the scene's passive identity.
    /// - Output: the same view with an optional current display receipt.
    /// - What: rotates the passive stamp on mount/rebind and clears it on unmount.
    /// - Dependencies: SwiftUI State and environment.
    package func body(content: Content) -> some View {
        let descriptor = Descriptor(sceneID: sceneID, chatID: chatID, projectRoot: projectRoot)
        let current = stamp?.descriptor == descriptor ? stamp?.owner : nil
        content
            .environment(\.passiveChatDisplayOwner, current)
            .onAppear { refresh(descriptor) }
            .onChange(of: descriptor) { _, next in refresh(next) }
            .onDisappear { stamp = nil }
    }

    /// - Input: the current mounted display descriptor.
    /// - Output: a fresh generation for a changed known scene/chat.
    /// - What: unknown identity remains nil; identical repeated layout does not rotate.
    /// - Dependencies: ChatTurnDisplayPolicy.Owner.
    private func refresh(_ descriptor: Descriptor) {
        guard let sceneID = descriptor.sceneID, let chatID = descriptor.chatID, !chatID.isEmpty else {
            stamp = nil
            return
        }
        guard stamp?.descriptor != descriptor else { return }
        stamp = Stamp(descriptor: descriptor, owner: .init(
            windowID: sceneID, chatID: chatID, displayGeneration: UUID()))
    }
}

/// Every passive text segment of an existing row gets the same provenance;
/// outside this row or during an uncertain rebind the receipt is nil.
@MainActor
package struct PassiveTextPoolRowScope: ViewModifier {
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @Environment(\.passiveChatDisplayOwner) private var display
    private let chatID: String?
    private let messageID: String

    /// - Input: exact existing row IDs, not its text or actions.
    /// - Output: a passive row environment modifier.
    /// - What: does not alter row identity, data or navigation.
    /// - Dependencies: none.
    package init(chatID: String?, messageID: String) {
        self.chatID = chatID
        self.messageID = messageID
    }

    /// - Input: existing row and current passive display stamp.
    /// - Output: the same row with optional coherent provenance.
    /// - What: nil on missing/mismatched scene, chat or row identity.
    /// - Dependencies: PassiveTextPoolRowReceipt.
    package func body(content: Content) -> some View {
        let receipt: PassiveTextPoolRowReceipt?
        if let display, display.windowID == sceneID, display.chatID == chatID, !messageID.isEmpty {
            receipt = PassiveTextPoolRowReceipt(display: display, messageID: messageID)
        } else {
            receipt = nil
        }
        return content.environment(\.passiveTextPoolRowReceipt, receipt)
    }
}
