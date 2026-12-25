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
        guard let capturedChat = self.chatID, let chatID,
              capturedChat.utf8.elementsEqual(chatID.utf8),
              self.projectRoot.utf8.elementsEqual(projectRoot.utf8) else { return nil }
        return capturedChat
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

    /// - Input: immutable row receipts.
    /// - Output: true only for the same display and byte-exact stored row ID.
    /// - What: prevents Unicode canonical aliases from sharing row provenance.
    /// - Dependencies: display owner identity and UTF-8 equality.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.display == rhs.display
            && lhs.display.chatID.utf8.elementsEqual(rhs.display.chatID.utf8)
            && lhs.messageID.utf8.elementsEqual(rhs.messageID.utf8)
    }
}

private struct PassiveChatDisplayOwnerKey: EnvironmentKey {
    static let defaultValue: ChatTurnDisplayPolicy.Owner? = nil
}

private struct PassiveChatDisplayRootKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct PassiveTextPoolRowReceiptKey: EnvironmentKey {
    static let defaultValue: PassiveTextPoolRowReceipt? = nil
}

extension EnvironmentValues {
    package var passiveChatDisplayOwner: ChatTurnDisplayPolicy.Owner? {
        get { self[PassiveChatDisplayOwnerKey.self] }
        set { self[PassiveChatDisplayOwnerKey.self] = newValue }
    }

    package var passiveChatDisplayRoot: String? {
        get { self[PassiveChatDisplayRootKey.self] }
        set { self[PassiveChatDisplayRootKey.self] = newValue }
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
    private let boundOwner: BoundOwner?
    @State private var stamp: Stamp?

    /// Exact authority from the same immutable structural feed stamp.
    /// A supplied but inconsistent binding must never use an independent owner.
    package struct BoundOwner: Equatable, Sendable {
        package let owner: ChatTurnDisplayPolicy.Owner
        package let projectRoot: String

        /// - Input: owner and root captured by the same structural stamp.
        /// - Output: immutable passive binding.
        /// - What: retains only identity metadata, never releases a layout.
        /// - Dependencies: none.
        package init(owner: ChatTurnDisplayPolicy.Owner, projectRoot: String) {
            self.owner = owner
            self.projectRoot = projectRoot
        }
    }

    private struct Descriptor: Equatable {
        let sceneID: UUID?
        let chatID: String?
        let projectRoot: String
        let boundOwner: BoundOwner?
    }

    private struct Stamp {
        let descriptor: Descriptor
        let owner: ChatTurnDisplayPolicy.Owner
    }

    /// - Input: already-displayed chat identity and project root metadata.
    /// - Output: a passive generation scope; no state or data source is changed.
    /// - What: records display rebinds independently of active application actions.
    /// - Dependencies: none.
    package init(chatID: String?, projectRoot: String, boundOwner: BoundOwner? = nil) {
        self.chatID = chatID
        self.projectRoot = projectRoot
        self.boundOwner = boundOwner
    }

    /// - Input: existing feed view and the scene's passive identity.
    /// - Output: the same view with an optional current display receipt.
    /// - What: rotates the passive stamp on mount/rebind and clears it on unmount.
    /// - Dependencies: SwiftUI State and environment.
    package func body(content: Content) -> some View {
        let descriptor = Descriptor(sceneID: sceneID, chatID: chatID, projectRoot: projectRoot,
                                    boundOwner: boundOwner)
        let current = currentOwner(descriptor)
        content
            .environment(\.passiveChatDisplayOwner, current)
            .environment(\.passiveChatDisplayRoot, current == nil ? nil : descriptor.projectRoot)
            .onAppear { refresh(descriptor) }
            .onChange(of: descriptor) { _, next in refresh(next) }
            .onDisappear { stamp = nil }
    }

    /// - Input: captured structural binding or independent mounted descriptor.
    /// - Output: a coherent exact owner, or nil.
    /// - What: structural mode reuses the receipt authority, never a second UUID.
    /// - Dependencies: passive scene/chat/root and independent stamp.
    private func currentOwner(_ descriptor: Descriptor) -> ChatTurnDisplayPolicy.Owner? {
        if let binding = descriptor.boundOwner {
            guard let scene = descriptor.sceneID, let chat = descriptor.chatID, !chat.isEmpty,
                  binding.owner.windowID == scene,
                  binding.owner.chatID.utf8.elementsEqual(chat.utf8),
                  binding.projectRoot.utf8.elementsEqual(descriptor.projectRoot.utf8) else { return nil }
            return binding.owner
        }
        return stamp?.descriptor == descriptor ? stamp?.owner : nil
    }

    /// - Input: the current mounted display descriptor.
    /// - Output: a fresh generation for a changed known scene/chat.
    /// - What: unknown identity remains nil; identical repeated layout does not rotate.
    /// - Dependencies: ChatTurnDisplayPolicy.Owner.
    private func refresh(_ descriptor: Descriptor) {
        guard descriptor.boundOwner == nil,
              let sceneID = descriptor.sceneID, let chatID = descriptor.chatID, !chatID.isEmpty else {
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
    @Environment(\.passiveChatDisplayRoot) private var actualDisplayRoot
    private let openingTiming: PassiveVisibleProseOpeningTiming.Ticket?
    private let chatID: String?
    private let messageID: String

    /// - Input: exact existing row IDs, not its text or actions.
    /// - Output: a passive row environment modifier.
    /// - What: does not alter row identity, data or navigation.
    /// - Dependencies: none.
    package init(chatID: String?, messageID: String,
                 proseOpeningTicket: PassiveVisibleProseOpeningTiming.Ticket? = nil) {
        self.chatID = chatID
        self.messageID = messageID
        self.openingTiming = proseOpeningTicket
    }

    /// - Input: existing row and current passive display stamp.
    /// - Output: the same row with optional coherent provenance.
    /// - What: nil on missing/mismatched scene, chat or row identity.
    /// - Dependencies: PassiveTextPoolRowReceipt.
    package func body(content: Content) -> some View {
        let receipt: PassiveTextPoolRowReceipt?
        if let display, let chatID, display.windowID == sceneID,
           display.chatID.utf8.elementsEqual(chatID.utf8), !messageID.isEmpty {
            receipt = PassiveTextPoolRowReceipt(display: display, messageID: messageID)
        } else {
            receipt = nil
        }
        let timing: PassiveVisibleProseOpeningTiming.RowTicket?
        if let openingTiming, let chatID, openingTiming.owner.windowID == sceneID,
           openingTiming.owner.chatID.utf8.elementsEqual(chatID.utf8), !messageID.isEmpty {
            // This exact actual display receipt, including root, is distinct
            // from the opening's panel visit token for short/lazy feeds.
            timing = .init(opening: openingTiming, display: display,
                           displayProjectRoot: actualDisplayRoot, messageID: messageID)
        } else {
            timing = nil
        }
        return content.environment(\.passiveTextPoolRowReceipt, receipt)
            .environment(\.passiveVisibleProseRowTicket, timing)
    }
}
