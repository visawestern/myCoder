import Foundation
import MyCoderCore
import MyCoderServices

/// Read-only authority for navigating a row already rendered by the ordinary
/// same-document prefix. It cannot admit a history edit or select a chat.
package struct OrdinaryInlineReadingTarget {
    let messageID: Data
    let pageID: UUID
    let nativeStamp: PassiveLazyPrependStamp
    let attachment: PassiveChatScrollReceipt

    /// - Input: requested ID, exact prefix marker identity and actual rendered messages.
    /// - Output: whether this prefix row has an ordinary display target.
    /// - What: no jump to folded/non-rendered rows or a byte-distinct equivalent ID.
    /// - Dependencies: the existing ordinary feed projection, not raw history membership.
    static func isRendered(_ id: String, prefixID: String?, display: [Message]) -> Bool {
        prefixID?.utf8.elementsEqual(id.utf8) == true
            && display.contains(where: { $0.id.utf8.elementsEqual(id.utf8) })
    }

    /// - Input: delayed target ID and the current valid publication/native attachment.
    /// - Output: true only for the same exact authorized target.
    /// - What: do not reinterpret a later same-ID remount or replacement page as permission.
    /// - Dependencies: immutable page ID, owner/visit stamp and document receipt.
    func matches(_ id: String, pageID: UUID, nativeStamp: PassiveLazyPrependStamp,
                 attachment: PassiveChatScrollReceipt) -> Bool {
        messageID.elementsEqual(id.utf8) && self.pageID == pageID
            && self.nativeStamp == nativeStamp && self.attachment == attachment
    }
}

extension ChatPanelView {
    /// - Input: one explicit read-only navigator or focus target.
    /// - Output: its bounded already-displayed inline receipt, or nil for the stock path.
    /// - What: do not seek or promote a saved row which is already in the ordinary native document.
    /// - Dependencies: exact live prefix, the normal MessageRow pipeline and local bridge.
    func captureMountedInlineReadingTarget(_ id: String) -> OrdinaryInlineReadingTarget? {
        guard inlineHistory.rows.contains(where: { $0.id.utf8.elementsEqual(id.utf8) }),
              let current = currentInlineReadingPublication(),
              let rows = ordinaryInlineRows(stamp: current.page.nativeStamp),
              OrdinaryInlineReadingTarget.isRendered(id, prefixID: rows.markers[id]?.row.messageID,
                                                     display: rows.feed.messages) else { return nil }
        return .init(messageID: Data(id.utf8), pageID: current.page.id,
                     nativeStamp: current.page.nativeStamp, attachment: current.attachment)
    }

    /// - Input: target ID and its optional display-only authority.
    /// - Output: true for the exact canonical ID or the unchanged inline publication.
    /// - What: an expired inline receipt never falls through to another source.
    /// - Dependencies: live owning document and legacy canonical path.
    func readingTargetIsCurrent(_ id: String, inline: OrdinaryInlineReadingTarget?) -> Bool {
        guard let inline else {
            return messageStore.messages.contains(where: { $0.id.utf8.elementsEqual(id.utf8) })
        }
        guard let current = currentInlineReadingPublication() else { return false }
        return inline.matches(id, pageID: current.page.id, nativeStamp: current.page.nativeStamp,
                              attachment: current.attachment)
    }

    /// - Input: current panel's scene, raw tail and inline history publication.
    /// - Output: exact visible visit's authorized page and native document attachment.
    /// - What: fail without resolving a process-wide or neighboring scroll view.
    /// - Dependencies: bounded saved-history source and owned workspace probe.
    private func currentInlineReadingPublication() -> (page: PassiveInlineHistoryPresentation,
                                                       attachment: PassiveChatScrollReceipt)? {
        guard let capture = inlineHistory.request?.capture,
              let stamp = passiveLazyPrepend.registry.stamp, stamp == capture.nativeStamp,
              ordinaryLatestTenCaptureIsCurrent(capture, allowOwnPaging: false),
              let page = inlineHistory.page(stamp: stamp),
              let handle = PassiveChatScrollHandle.mountedWorkspace(ownerID: stamp.owner.windowID, bridge: chatScrollBridge),
              let attachment = handle.attachmentReceipt() else { return nil }
        return (page, attachment)
    }
}
