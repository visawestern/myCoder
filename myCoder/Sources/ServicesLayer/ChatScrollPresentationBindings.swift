import AppKit
import Foundation
import SwiftUI

/// Weak handle reference avoids making the scene handle its own callback owner.
private final class ChatScrollPresentationHandleReference {
    weak var value: PassiveChatScrollHandle?
    init(_ value: PassiveChatScrollHandle) { self.value = value }
}

/// The original passive scroll callbacks of one presented chat. The scene
/// identity is only an ownership fence, never a command or backend destination.
package struct ChatScrollPresentationCallbacks {
    package let sceneID: UUID?
    let owner: AnyObject
    let mountID: UUID
    let hasWorkspaceBridge: Bool
    package private(set) weak var workspaceBridge: ChatScrollBridge?
    private let handleReference: ChatScrollPresentationHandleReference?
    var hasExplicitHandle: Bool { handleReference != nil }
    var handle: PassiveChatScrollHandle? { handleReference?.value }
    /// A vanished scoped presentation cannot silently become a process diagnostic.
    @MainActor package var signalBridge: ChatScrollBridge? {
        if hasExplicitHandle { return handle?.nativeBridge }
        return hasWorkspaceBridge ? workspaceBridge : .shared
    }
    let anchorJumper: (String, UnitPoint) -> Void
    let onScroll: (ChatScrollBridge.Snapshot) -> Void
    let onGeometryChange: () -> Void

    package init(sceneID: UUID?, owner: AnyObject, mountID: UUID, handle: PassiveChatScrollHandle? = nil,
                 workspaceBridge: ChatScrollBridge? = nil,
                 anchorJumper: @escaping (String, UnitPoint) -> Void,
                 onScroll: @escaping (ChatScrollBridge.Snapshot) -> Void,
                 onGeometryChange: @escaping () -> Void) {
        self.sceneID = sceneID
        self.owner = owner
        self.mountID = mountID
        self.hasWorkspaceBridge = workspaceBridge != nil
        self.workspaceBridge = workspaceBridge
        self.handleReference = handle.map(ChatScrollPresentationHandleReference.init)
        self.anchorJumper = anchorJumper
        self.onScroll = onScroll
        self.onGeometryChange = onGeometryChange
    }
}

/// Existing process diagnostic bridge may still choose its native scroll as
/// before. Only passive callback ownership is separated: another scroll view
/// can neither replace these callbacks nor release their native attachment.
@MainActor
final class ChatScrollPresentationBindings {
    @MainActor
    private final class Entry {
        let lease: UUID
        let claim: UInt64
        weak var probe: NSView?
        weak var scroll: NSScrollView?
        weak var clip: NSClipView?
        weak var window: NSWindow?
        var callbacks: ChatScrollPresentationCallbacks

        /// - Input: exact native probe, scroll, lease and its passive callback values.
        /// - Output: a weak native attachment record.
        /// - What: never owns another window or keeps its native view alive.
        /// - Dependencies: exact native object identities.
        init(lease: UUID, claim: UInt64, probe: NSView, scroll: NSScrollView,
             callbacks: ChatScrollPresentationCallbacks) {
            self.lease = lease
            self.claim = claim
            self.probe = probe
            self.scroll = scroll
            clip = scroll.contentView
            window = scroll.window
            self.callbacks = callbacks
        }

        var isCurrent: Bool {
            guard let probe, let scroll, let clip, let window else { return false }
            return probe.window === window && scroll.window === window
                && scroll.contentView === clip && clip.window === window
                && ChatScrollBridge.ownedScroll(from: probe) === scroll
        }
    }

    private final class ActiveOwner {
        weak var value: AnyObject?
        init(_ value: AnyObject) { self.value = value }
    }

    /// Weak high-water receipt for each actual native view. It survives the
    /// newer lease's teardown only while that same native scroll still exists.
    private final class HighestClaim {
        let order: UInt64
        weak var scroll: NSScrollView?
        weak var probe: NSView?

        init(order: UInt64, scroll: NSScrollView, probe: NSView) {
            self.order = order
            self.scroll = scroll
            self.probe = probe
        }
    }

    private let sceneID: UUID?
    private var highestSceneClaim: HighestClaim?

    init(sceneID: UUID? = nil) {
        self.sceneID = sceneID
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var highestClaims: [ObjectIdentifier: HighestClaim] = [:]
    private var activeMounts: [UUID: ActiveOwner] = [:]
    private var claimOrder: UInt64 = 0

    /// - Input: a newly configured native probe, before any delayed attach.
    /// - Output: monotonically ordered process-local passive claim receipt.
    /// - What: a delayed first attachment cannot outrank a later-created probe.
    /// - Dependencies: only this MainActor-local counter.
    func reserveClaim() -> UInt64 {
        claimOrder &+= 1
        return claimOrder
    }

    /// - Input: the existing mounted panel after its ordinary initial setup.
    /// - Output: that same weak callback owner ready to receive native samples.
    /// - What: probe attachment alone never starts lifecycle callbacks early.
    /// - Dependencies: exact per-panel object identity.
    func activate(owner: AnyObject, mountID: UUID) {
        activeMounts[mountID] = ActiveOwner(owner)
    }

    /// - Input: the exact existing panel object and its mounted reader identity.
    /// - Output: only that reader's readiness removed.
    /// - What: a previous reader cannot deactivate its successor when they share the panel object.
    /// - Dependencies: exact weak owner and mount UUID.
    func deactivate(owner: AnyObject, mountID: UUID) {
        if activeMounts[mountID]?.value === owner {
            activeMounts.removeValue(forKey: mountID)
        }
    }

    /// - Input: newly attached exact probe and its native scroll.
    /// - Output: whether this lease claimed its physical scroll.
    /// - What: a different native scroll retains its own callbacks; an
    ///   ambiguous live different-scene claim to the same scroll is denied.
    /// - Dependencies: exact probe/window and current weak entries.
    func register(lease: UUID, claim: UInt64, probe: NSView, scroll: NSScrollView,
                  callbacks: ChatScrollPresentationCallbacks) -> Bool {
        guard sceneID == nil || callbacks.sceneID == sceneID else { return false }
        guard let window = scroll.window, probe.window === window,
              scroll.contentView.window === window, ChatScrollBridge.ownedScroll(from: probe) === scroll else { return false }
        prune()
        let key = ObjectIdentifier(scroll)
        if let previous = entries[key], previous.isCurrent,
           previous.callbacks.sceneID != callbacks.sceneID { return false }
        if let highest = highestClaims[key], highest.scroll === scroll {
            guard claim > highest.order || (claim == highest.order && highest.probe === probe) else { return false }
        }
        if sceneID != nil {
            // A local scene has one current physical presentation even when
            // old and new documents overlap. Lower first claims cannot revive it.
            if let highest = highestSceneClaim {
                guard claim > highest.order || (claim == highest.order && highest.probe === probe) else { return false }
            }
            highestSceneClaim = HighestClaim(order: claim, scroll: scroll, probe: probe)
            entries.removeAll()
        }
        highestClaims[key] = HighestClaim(order: claim, scroll: scroll, probe: probe)
        entries[key] = Entry(lease: lease, claim: claim, probe: probe, scroll: scroll, callbacks: callbacks)
        return true
    }

    /// - Input: existing probe's exact live lease and replacement passive closures.
    /// - Output: true only while that probe still owns its physical scroll.
    /// - What: an old overlapping probe cannot reclaim a newer binding by updating.
    /// - Dependencies: exact lease/probe/scroll identities.
    func update(lease: UUID, probe: NSView, scroll: NSScrollView,
                callbacks: ChatScrollPresentationCallbacks) -> Bool {
        guard let entry = entries[ObjectIdentifier(scroll)], entry.lease == lease,
              entry.probe === probe, entry.scroll === scroll, entry.isCurrent,
              entry.callbacks.sceneID == callbacks.sceneID, entry.callbacks.mountID == callbacks.mountID,
              entry.callbacks.hasExplicitHandle == callbacks.hasExplicitHandle,
              entry.callbacks.hasWorkspaceBridge == callbacks.hasWorkspaceBridge,
              entry.callbacks.workspaceBridge === callbacks.workspaceBridge,
              entry.callbacks.handle === callbacks.handle, entry.callbacks.owner === callbacks.owner else { return false }
        entry.callbacks = callbacks
        return true
    }

    /// - Input: original native probe lease and previous exact scroll.
    /// - Output: whether that single existing attachment was removed.
    /// - What: stale teardown never removes a replacement or a different scene.
    /// - Dependencies: exact stored identities, even during native removal.
    func remove(lease: UUID, probe: NSView, scroll: NSScrollView) -> Bool {
        let key = ObjectIdentifier(scroll)
        guard let entry = entries[key], entry.lease == lease,
              entry.probe === probe, entry.scroll === scroll else { return false }
        entries.removeValue(forKey: key)
        // Native clip/window replacement may occur without a new panel appearance.
        // The distinct panel lifecycle, not a probe's teardown, controls readiness.
        return true
    }

    /// - Input: the local bridge's exact bound native scroll and observer epoch.
    /// - Output: opaque receipt only for a ready immutable scene/reader.
    /// - What: late local work cannot borrow a new mount or native attachment.
    /// - Dependencies: active weak native registration and reader readiness.
    func activeReceipt(for scroll: NSScrollView, epoch: UUID, workspaceOwner: UUID? = nil) -> PassiveChatScrollReceipt? {
        guard let entry = entries[ObjectIdentifier(scroll)], entry.scroll === scroll, entry.isCurrent,
              let sceneID = sceneID ?? workspaceOwner, entry.callbacks.sceneID == sceneID,
              workspaceOwner == nil || (workspaceOwner == sceneID && entry.callbacks.hasWorkspaceBridge),
              let clip = entry.clip, let window = entry.window, let document = scroll.documentView,
              document.window === window, entry.probe?.isDescendant(of: document) == true,
              activeMounts[entry.callbacks.mountID]?.value === entry.callbacks.owner else { return nil }
        return .init(sceneID: sceneID, mountID: entry.callbacks.mountID, lease: entry.lease,
                     scroll: ObjectIdentifier(scroll), clip: ObjectIdentifier(clip),
                     document: ObjectIdentifier(document), window: ObjectIdentifier(window), bindingEpoch: epoch)
    }

    /// - Input: the bridge's currently bound actual native scroll.
    /// - Output: only that scroll's valid existing presentation callbacks.
    /// - What: never substitute another scene's callbacks on a diagnostic fallback.
    /// - Dependencies: weak exact native identity.
    func callbacks(for scroll: NSScrollView?) -> ChatScrollPresentationCallbacks? {
        guard let scroll, let entry = entries[ObjectIdentifier(scroll)],
              entry.scroll === scroll, entry.isCurrent,
              activeMounts[entry.callbacks.mountID]?.value === entry.callbacks.owner else { return nil }
        return entry.callbacks
    }

    /// - Input: offered native scroll.
    /// - Output: whether an ordinary probe currently owns it, even before activation.
    /// - What: unowned teardown cannot discard a not-yet-ready peer presentation.
    /// - Dependencies: weak exact attachment record.
    func owns(_ scroll: NSScrollView?) -> Bool {
        guard let scroll, let entry = entries[ObjectIdentifier(scroll)] else { return false }
        return entry.scroll === scroll && entry.isCurrent
    }

    /// An ordinary attachment suppresses unowned legacy callback fallback.
    var hasCurrent: Bool {
        prune()
        return !entries.isEmpty
    }

    /// - Input: no retained native object.
    /// - Output: only still-attached weak records.
    /// - What: stale view destruction cannot keep obsolete callbacks alive indefinitely.
    /// - Dependencies: exact weak native mapping.
    private func prune() {
        entries = entries.filter { $0.value.isCurrent }
        highestClaims = highestClaims.filter { $0.value.scroll != nil }
        activeMounts = activeMounts.filter { $0.value.value != nil }
    }
}

extension ChatScrollBridge {
    // The old mutable properties remain for direct diagnostic fixtures.
    // Ordinary native probes supply their own callback record instead.
    package var anchorJumper: ((String, UnitPoint) -> Void)? {
        get {
            if let owned = presentationBindings.callbacks(for: scrollView) { return owned.anchorJumper }
            return passiveSceneID != nil || presentationBindings.hasCurrent ? nil : legacyAnchorJumper
        }
        set { legacyAnchorJumper = newValue }
    }

    package var onScroll: ((Snapshot) -> Void)? {
        get {
            if let owned = presentationBindings.callbacks(for: scrollView) { return owned.onScroll }
            return passiveSceneID != nil || presentationBindings.hasCurrent ? nil : legacyOnScroll
        }
        set { legacyOnScroll = newValue }
    }

    package var onGeometryChange: (() -> Void)? {
        get {
            if let owned = presentationBindings.callbacks(for: scrollView) { return owned.onGeometryChange }
            return passiveSceneID != nil || presentationBindings.hasCurrent ? nil : legacyOnGeometryChange
        }
        set { legacyOnGeometryChange = newValue }
    }

    /// - Input: this local bridge's actual current native attachment and active reader.
    /// - Output: opaque immutable receipt or nil while unbound/not ready.
    /// - What: direct fixture or diagnostic bridge cannot manufacture a local scene receipt.
    /// - Dependencies: exact local native lease and observer epoch.
    func currentPassiveReceipt() -> PassiveChatScrollReceipt? {
        guard passiveSceneID != nil, let scroll = passiveBoundScrollView else { return nil }
        return presentationBindings.activeReceipt(for: scroll, epoch: bindingEpoch)
    }

    /// - Input: actual native probe view, with no window-scan fallback.
    /// - Output: its enclosing scroll, or nil while the exact hierarchy is unavailable.
    /// - What: preserves the existing ancestor lookup without borrowing a peer window.
    /// - Dependencies: AppKit's actual native hierarchy.
    static func ownedScroll(from probe: NSView) -> NSScrollView? {
        if let scroll = probe.enclosingScrollView { return scroll }
        var candidate = probe.superview
        while let current = candidate {
            if let scroll = current as? NSScrollView { return scroll }
            candidate = current.superview
        }
        return nil
    }

    /// - Input: the panel completing its original initial scroll setup.
    /// - Output: its exact currently bound sample if the probe has already attached.
    /// - What: never invoke another owner's callbacks for the initial snapshot.
    /// - Dependencies: existing native mapping and callback admission.
    package func activatePresentation(owner: AnyObject, mountID: UUID) {
        presentationBindings.activate(owner: owner, mountID: mountID)
        guard let scrollView, let callbacks = presentationBindings.callbacks(for: scrollView),
              callbacks.owner === owner, callbacks.mountID == mountID else { return }
        callbacks.onScroll(snapshot(for: scrollView))
    }

    /// - Input: the retiring reader's exact panel object and mount UUID.
    /// - Output: only that reader's passive callback readiness ended.
    /// - What: native teardown remains exact; a successor is untouched.
    /// - Dependencies: presentationBindings.
    package func deactivatePresentation(owner: AnyObject, mountID: UUID) {
        presentationBindings.deactivate(owner: owner, mountID: mountID)
    }

    /// - Input: a new native probe's configuration before its asynchronous attach.
    /// - Output: one locally ordered passive attachment claim.
    /// - What: never changes the bridge's current native binding.
    /// - Dependencies: exact MainActor claim registry.
    func reservePresentationClaim() -> UInt64 {
        presentationBindings.reserveClaim()
    }

    /// - Input: new exact native probe lease and its existing passive callbacks.
    /// - Output: true if registered and bound to its actual scroll.
    /// - What: the prior diagnostic binding rule is unchanged; callback ownership isn't global.
    /// - Dependencies: exact presentation record and existing native bind.
    @discardableResult
    func attachPresentation(lease: UUID, claim: UInt64, probe: NSView, scroll: NSScrollView,
                            callbacks: ChatScrollPresentationCallbacks) -> Bool {
        if callbacks.hasExplicitHandle {
            guard callbacks.handle?.nativeBridge === self else { return false }
        } else if callbacks.hasWorkspaceBridge, callbacks.workspaceBridge !== self {
            return false
        }
        guard presentationBindings.register(lease: lease, claim: claim, probe: probe, scroll: scroll, callbacks: callbacks)
        else { return false }
        bind(scroll, notifyOwnedInitial: true)
        return true
    }

    /// - Input: exact still-current probe lease and updated view closures.
    /// - Output: whether the original update may bind that native scroll.
    /// - What: stale probe refresh never claims a newer owner's attachment.
    /// - Dependencies: exact presentation record.
    @discardableResult
    func updatePresentation(lease: UUID, probe: NSView, scroll: NSScrollView,
                            callbacks: ChatScrollPresentationCallbacks) -> Bool {
        if callbacks.hasExplicitHandle {
            guard callbacks.handle?.nativeBridge === self else { return false }
        } else if callbacks.hasWorkspaceBridge, callbacks.workspaceBridge !== self {
            return false
        }
        guard presentationBindings.update(lease: lease, probe: probe, scroll: scroll, callbacks: callbacks)
        else { return false }
        bind(scroll)
        return true
    }

    /// - Input: exact retiring native probe and lease.
    /// - Output: removes that callback record, and detaches only its own current native binding.
    /// - What: another window's callback and observer survive stale/peer teardown.
    /// - Dependencies: exact presentation record and existing detach behavior.
    func detachPresentation(lease: UUID, probe: NSView, scroll: NSScrollView) {
        guard presentationBindings.remove(lease: lease, probe: probe, scroll: scroll) else { return }
        if scrollView === scroll { detachBoundScroll() }
    }
}
