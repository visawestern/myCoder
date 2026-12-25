import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Existing passive structural navigation and exact publication tickets.
/// This responsibility is separate from the geometry/read lifecycle.
extension ChatPanelView {
    /// - Input: an explicit user navigation/focus request for a potentially hidden resident row.
    /// - Output: true when ordinary navigation must wait for exact reveal publication.
    /// - What: no model action is changed; the original UI callback runs only on matching eager IDs.
    /// - Dependencies: structural window and exact interaction ticket.
    package func requestStructuralNavigation(
        targetID: String, intent: PassiveStructuralPanelRuntime.NavigationIntent, proxy: ScrollViewProxy
    ) -> Bool {
        if requestLazyStructuralNavigation(targetID: targetID, intent: intent, proxy: proxy) { return true }
        let runtime = passiveStructuralRuntime
        guard var window = runtime.window, window.canonicalIDs.contains(targetID) else { return false }
        // Explicit selection no longer preserves the prior reading anchor.
        // Both already-presented and newly revealed targets receive a
        // publication and interaction ticket before calling a proxy.
        if !window.presentedIDs.contains(targetID) {
            guard case .reveal(let plan) = window.planExplicitTarget(
                targetID, owner: window.owner, revision: window.revision), window.commit(plan) else { return true }
            releaseTailFollow()
            runtime.anchor.cancel()
            runtime.window = window
            passiveStructuralPublicationPulse = UUID()
        }
        guard let ticket = window.navigationTicket(targetID: targetID) else { return true }
        let pending = PassiveStructuralPanelRuntime.PendingNavigation(
            authority: .init(ticket: ticket, interactionID: runtime.interactionID), intent: intent)
        if structuralNavigationStillPublished(pending.authority) {
            runStructuralNavigation(pending, proxy: proxy)
        } else {
            runtime.pendingNavigation = pending
        }
        return true
    }

    /// - Input: exact pending UI intent and live proxy.
    /// - Output: original requested view navigation or no-op.
    /// - What: revalidate current publication/interaction before applying any proxy action.
    /// - Dependencies: navigator, focus and bridge UI callbacks.
    package func runStructuralNavigation(_ pending: PassiveStructuralPanelRuntime.PendingNavigation,
                                         proxy: ScrollViewProxy) {
        guard structuralNavigationStillPublished(pending.authority) else { return }
        let targetID = pending.authority.ticket.targetID
        switch pending.intent {
        case .navigator:
            revealNavigatorMessage(targetID, proxy: proxy, presentationTicket: pending.authority)
        case .focus(let requestID):
            guard let request = appState.messageFocusRequest, request.id == requestID,
                  request.messageID == targetID else { return }
            revealFocusedMessage(request, proxy: proxy, presentationTicket: pending.authority)
        case .bridge(let anchor):
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(targetID, anchor: anchor) }
        }
    }

    /// - Input: optional structural navigation authority.
    /// - Output: true for ordinary path or exact current structural ticket.
    /// - What: reject stale delayed proxy callbacks on user input, scope, source or publication change.
    /// - Dependencies: runtime interaction and native published IDs.
    package func structuralNavigationStillPublished(
        _ authority: PassiveStructuralPanelRuntime.NavigationAuthority?
    ) -> Bool {
        guard let authority else { return true }
        if lazyStructuralNavigationStillPublished(authority) { return true }
        let runtime = passiveStructuralRuntime
        guard let state = runtime.window, let published = runtime.published,
              runtime.interactionID == authority.interactionID else { return false }
        return published.stamp.layoutRevision == runtime.sourceRevision
            && state.mayNavigate(authority.ticket, publishedOwner: published.stamp.owner,
                                 publishedRevision: published.stamp.revision, publishedIDs: published.ids)
    }

    /// Explicit canonical seek to an unloaded target may use the existing
    /// active store paging path; reveal all previously hidden resident rows.
    /// - Input: explicit target outside the resident window.
    /// - Output: all canonical resident rows available to existing seek.
    /// - What: clear only passive filtering before existing unmodified canonical history load.
    /// - Dependencies: runtime projection and existing seek path.
    package func exposeStructuralRowsForCanonicalSeek() {
        discardLazyStructuralProjection()
        let runtime = passiveStructuralRuntime
        guard runtime.window?.hasHiddenCanonicalRows == true else { return }
        runtime.anchor.cancel()
        runtime.discardPendingProjection()
        passiveStructuralPublicationPulse = UUID()
    }
}
