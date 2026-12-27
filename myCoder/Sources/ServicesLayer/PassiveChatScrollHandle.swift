import AppKit
import Foundation
import SwiftUI

/// Opaque receipt of one exact active reader and its native attachment.
/// The caller can revalidate it, but cannot select or operate another window.
package struct PassiveChatScrollReceipt: Equatable, Sendable {
    let sceneID: UUID
    let mountID: UUID
    let lease: UUID
    let scroll: ObjectIdentifier
    let clip: ObjectIdentifier
    let document: ObjectIdentifier
    let window: ObjectIdentifier
    let bindingEpoch: UUID
}

/// The only package-visible interface to a local passive native scroller.
/// No process diagnostics, remote input, mouse/keyboard posting, or API
/// action methods are exposed. The existing shared route remains separate.
@MainActor
package final class PassiveChatScrollHandle {
    package let sceneID: UUID?
    package let isDirectFixture: Bool
    // Module-internal only: the real native probe and exact existing
    // diagnostic correspondence may access this object, not UI clients.
    let nativeBridge: ChatScrollBridge?

    private init(sceneID: UUID?, directFixture: Bool, bridge: ChatScrollBridge?) {
        self.sceneID = sceneID
        isDirectFixture = directFixture
        nativeBridge = bridge
    }

    /// - Input: immutable ordinary workspace scene owner.
    /// - Output: its private local passive handle.
    /// - What: does not bind, select or dispatch any active operation.
    /// - Dependencies: strict scene-native bridge factory.
    package static func scene(ownerID: UUID) -> PassiveChatScrollHandle {
        .init(sceneID: ownerID, directFixture: false,
              bridge: ChatScrollBridge.makePassivePresentationBridge(sceneID: ownerID))
    }

    /// - Input: explicitly direct UI fixture with no workspace scene.
    /// - Output: passive compatibility handle for its existing process bridge.
    /// - What: retains the original direct-fixture path only.
    /// - Dependencies: existing shared bridge.
    package static func directFixture() -> PassiveChatScrollHandle {
        .init(sceneID: nil, directFixture: true, bridge: .shared)
    }

    /// - Input: missing or mismatched ordinary scene owner.
    /// - Output: an inert handle with no native or shared destination.
    /// - What: fails closed instead of resolving another window.
    /// - Dependencies: no bridge.
    package static func unavailable() -> PassiveChatScrollHandle {
        .init(sceneID: nil, directFixture: false, bridge: nil)
    }

    /// - Input: Scene and the native bridge of its already mounted chat.
    /// - Output: A handle that requires the exact live mount receipt for each new reservation.
    /// - What: Borrow the existing scroll without registering another presentation or observer.
    /// - Dependencies: ChatScrollPresentationBindings checks the window, owner, document and lease.
    package static func mountedWorkspace(ownerID: UUID, bridge: ChatScrollBridge) -> PassiveChatScrollHandle? {
        guard bridge !== ChatScrollBridge.shared, bridge.passiveSceneID == nil else { return nil }
        return PassiveChatScrollHandle(sceneID: ownerID, directFixture: false, bridge: bridge)
    }

    package var hasCurrentNativeMapping: Bool { nativeBridge?.passiveBoundScrollView != nil }

    /// - Input: current exact mounted reader or explicit direct fixture.
    /// - Output: its opaque native receipt, nil for direct/unavailable.
    /// - What: never captures a foreign or not-yet-ready reader.
    /// - Dependencies: local active native lease.
    package func attachmentReceipt() -> PassiveChatScrollReceipt? {
        guard !isDirectFixture, let nativeBridge else { return nil }
        if nativeBridge.passiveSceneID == nil {
            guard let sceneID, let scroll = nativeBridge.passiveBoundScrollView,
                  nativeBridge.presentationBindings.callbacks(for: scroll)?.workspaceBridge === nativeBridge else { return nil }
            return nativeBridge.presentationBindings.activeReceipt(
                for: scroll, epoch: nativeBridge.bindingEpoch, workspaceOwner: sceneID)
        }
        return nativeBridge.currentPassiveReceipt()
    }

    /// - Input: previously captured native reader receipt.
    /// - Output: true only for the same exact current local reader.
    /// - What: nil preserves only the explicit direct fixture path.
    /// - Dependencies: current opaque attachment receipt.
    package func acceptsCurrent(_ receipt: PassiveChatScrollReceipt?) -> Bool {
        if isDirectFixture { return receipt == nil }
        guard let receipt else { return false }
        return attachmentReceipt() == receipt
    }

    /// - Input: captured receipt and the native row registry's exact mapping.
    /// - Output: true only for the same scene, reader and document/clip/window.
    /// - What: a valid scene receipt alone cannot authorize a different native scroller.
    /// - Dependencies: local attachment and exact native mapping.
    package func acceptsCurrent(_ receipt: PassiveChatScrollReceipt?,
                                expectedMapping: ChatScrollPrependMapping) -> Bool {
        if isDirectFixture { return receipt == nil }
        guard acceptsCurrent(receipt), let scroll = nativeBridge?.passiveBoundScrollView else { return false }
        return ChatScrollPrependMapping(scrollView: scroll) == expectedMapping
    }

    /// - Input: exact existing mounted reader identity.
    /// - Output: only this reader's readiness enabled.
    /// - What: initial snapshot delivery remains attached to the local native probe.
    /// - Dependencies: exact native bridge.
    package func activatePresentation(owner: AnyObject, mountID: UUID) {
        nativeBridge?.activatePresentation(owner: owner, mountID: mountID)
    }

    /// - Input: exact retiring reader identity.
    /// - Output: only that reader's callback readiness disabled.
    /// - What: a stale peer cannot turn off its successor.
    /// - Dependencies: exact native bridge.
    package func deactivatePresentation(owner: AnyObject, mountID: UUID) {
        nativeBridge?.deactivatePresentation(owner: owner, mountID: mountID)
    }

    /// - Input: current actual native scene.
    /// - Output: local snapshot or empty when unavailable.
    /// - What: never scan a peer window for passive layout state.
    /// - Dependencies: native bridge scope.
    package func currentSnapshot() -> ChatScrollBridge.Snapshot {
        nativeBridge?.currentSnapshot() ?? .empty
    }

    package var scrollBackingScale: CGFloat { nativeBridge?.scrollBackingScale ?? 1 }
    package var lastUserScrollAt: Date? {
        guard isDirectFixture || hasCurrentNativeMapping else { return nil }
        return nativeBridge?.lastUserScrollAt
    }
    package var isLiveScrolling: Bool {
        guard isDirectFixture || hasCurrentNativeMapping else { return false }
        return nativeBridge?.isLiveScrolling == true
    }

    /// - Input: observation time.
    /// - Output: local live or recent input state.
    /// - What: a foreign or detached native scene is never considered scrolling.
    /// - Dependencies: local bridge gesture state.
    package func isUserScrolling(now: Date = Date()) -> Bool {
        nativeBridge?.isUserScrolling(now: now) == true
    }

    /// - Input: actual same-reader snapshot.
    /// - Output: the existing one-shot local input origin if valid.
    /// - What: retains original physical tail-return policy.
    /// - Dependencies: local bridge gesture evidence.
    package func consumeUserScrollOrigin(at snapshot: ChatScrollBridge.Snapshot) -> ChatScrollBridge.Snapshot? {
        nativeBridge?.consumeUserScrollOrigin(at: snapshot)
    }

    /// - Input: original local explicit jump/opening gesture reset.
    /// - Output: only this bridge's obsolete gesture origin cleared.
    /// - What: does not change any peer or native position.
    /// - Dependencies: existing bridge input fields.
    package func clearGesture() {
        nativeBridge?.lastUserScrollAt = nil
        nativeBridge?.userScrollOrigin = nil
    }

    /// - Input: actual local SwiftUI user phase.
    /// - Output: local gesture evidence; no action or event dispatch.
    /// - What: preserves the existing user-intent capture.
    /// - Dependencies: exact native bridge.
    package func noteUserScrollIntent() { nativeBridge?.noteUserScrollIntent() }

    /// - Input: existing app-local wheel event.
    /// - Output: local gesture/counter only for its exact native scene.
    /// - What: never posts or redirects an event.
    /// - Dependencies: local bridge membership check.
    package func noteWheelEvent(_ event: NSEvent) { nativeBridge?.noteWheelEvent(event) }

    /// - Input: existing app-local key event.
    /// - Output: local gesture evidence only when exact feed owns focus.
    /// - What: never posts or redirects an event.
    /// - Dependencies: local bridge focus check.
    package func noteKeyEvent(_ event: NSEvent) { nativeBridge?.noteKeyEvent(event) }

    /// - Input: existing native event.
    /// - Output: true only for its attached local scroller.
    /// - What: does not borrow global pointer/window authority.
    /// - Dependencies: local native membership.
    package func isEventOverChat(_ event: NSEvent) -> Bool { nativeBridge?.isEventOverChat(event) == true }

    /// - Input: existing native event.
    /// - Output: true only for this local feed's focus.
    /// - What: no focus change or global-window lookup.
    /// - Dependencies: local native focus membership.
    package func isFocusInChat(_ event: NSEvent) -> Bool { nativeBridge?.isFocusInChat(event) == true }

    /// - Input: existing app-local monitor installed by this panel.
    /// - Output: passive diagnostic marker only.
    /// - What: no new monitor registration.
    /// - Dependencies: local bridge counter.
    package func noteScrollMonitorInstalled() { nativeBridge?.noteScrollMonitorInstalled() }

    /// - Input: existing verified local tail-follow or explicit jump.
    /// - Output: its same native scroller pinned under the existing rules.
    /// - What: no movement when the local mapping is stale or unavailable.
    /// - Dependencies: existing exact native pin implementation.
    package func pinToBottom() { nativeBridge?.pinToBottom() }

    /// - Input: existing local row-anchor lifecycle cancellation.
    /// - Output: only this bridge's obsolete anchors removed.
    /// - What: never disarms another scene.
    /// - Dependencies: local bridge.
    package func disarmPrependAnchors() { nativeBridge?.disarmPrependAnchors() }

    /// - Input: original local row frames and time.
    /// - Output: original scoped row correction result.
    /// - What: forwards unchanged stock geometry math on the same native owner.
    /// - Dependencies: local bridge.
    package func correctPrependRow(frames: [String: CGRect], now: Date = Date()) -> Bool {
        nativeBridge?.correctPrependRow(frames: frames, now: now) == true
    }

    /// - Input: original stock row frames at pre-apply.
    /// - Output: same local compensation reservation; unavailable is no-op.
    /// - What: does not acquire another scene's anchor.
    /// - Dependencies: local bridge.
    package func armPrependAnchor(rowFrames: [String: CGRect] = [:], now: Date = Date()) {
        nativeBridge?.armPrependAnchor(rowFrames: rowFrames, now: now)
    }

    /// - Input: original stock frames and exact local native mapping.
    /// - Output: its existing typed compensation token or nil.
    /// - What: never uses a foreign global scroller.
    /// - Dependencies: local bridge mapping and lease.
    package func armPrependAnchorOwned(rowFrames: [String: CGRect] = [:],
                                       expectedMapping: ChatScrollPrependMapping,
                                       now: Date = Date()) -> ChatScrollLegacyPrependLease? {
        nativeBridge?.armPrependAnchorOwned(rowFrames: rowFrames, expectedMapping: expectedMapping, now: now)
    }

    /// - Input: exact previously captured local lease.
    /// - Output: whether this bridge currently owns it.
    /// - What: a peer or retired token cannot match.
    /// - Dependencies: local exact legacy lease.
    package func ownsLegacyPrepend(_ lease: ChatScrollLegacyPrependLease) -> Bool {
        nativeBridge?.ownsLegacyPrepend(lease) == true
    }

    /// - Input: actual local frames, original exact token and time.
    /// - Output: original same-native correction result.
    /// - What: no correction of another scene or expired token.
    /// - Dependencies: local bridge exact row compensation.
    package func correctPrependRowOwned(frames: [String: CGRect], lease: ChatScrollLegacyPrependLease,
                                        now: Date = Date()) -> Bool {
        nativeBridge?.correctPrependRowOwned(frames: frames, lease: lease, now: now) == true
    }

    /// - Input: exact previously issued compensation token.
    /// - Output: only matching local state retired.
    /// - What: a stale completion cannot disarm a newer scene/reader.
    /// - Dependencies: local bridge owned compensation.
    package func finishPrependIfOwned(_ lease: ChatScrollLegacyPrependLease) -> Bool {
        nativeBridge?.finishPrependIfOwned(lease) == true
    }

    /// - Input: stock compensation observation time.
    /// - Output: conservative veto while a live anchor exists or mapping is unknown.
    /// - What: explicit direct fixture retains its old unmounted expiry check.
    /// - Dependencies: local bridge anchor evidence.
    package func hasLiveStockAnchor(now: Date = Date()) -> Bool {
        guard let nativeBridge, isDirectFixture || hasCurrentNativeMapping else { return true }
        return nativeBridge.prependAnchor.map { now < $0.expiresAt } == true
            || nativeBridge.prependRowAnchor.map { now < $0.expiresAt } == true
    }
}
