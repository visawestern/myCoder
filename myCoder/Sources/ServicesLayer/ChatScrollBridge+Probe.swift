import Foundation
import AppKit
import SwiftUI
import MyCoderCore
import MyCoderStorage

/// Zero-size probe placed inside the chat ScrollView. The ordinary panel
/// supplies its existing passive callbacks at this actual native attachment.
package struct ChatScrollProbe: NSViewRepresentable {
    private let presentation: ChatScrollPresentationCallbacks?

    package init(presentation: ChatScrollPresentationCallbacks? = nil) {
        self.presentation = presentation
    }

    /// - Input: SwiftUI context.
    /// - Output: the transparent native probe.
    /// - What: retains its presentation configuration before native insertion.
    /// - Dependencies: ChatScrollProbeView.
    package func makeNSView(context: Context) -> NSView {
        let view = ChatScrollProbeView()
        view.configure(presentation)
        return view
    }

    /// - Input: existing probe and updated SwiftUI callbacks.
    /// - Output: no active operation.
    /// - What: refreshes only this exact instance's existing native binding.
    /// - Dependencies: ChatScrollProbeView.configure.
    package func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ChatScrollProbeView)?.configure(presentation)
    }

    /// - Input: this retiring native probe and its empty coordinator.
    /// - Output: its own registration invalidated.
    /// - What: another native attachment remains untouched.
    /// - Dependencies: ChatScrollProbeView.invalidate.
    package static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? ChatScrollProbeView)?.invalidate()
    }
}

@MainActor
package final class ChatScrollProbeView: NSView {
    package override var isFlipped: Bool { true }
    package override var intrinsicContentSize: NSSize { .zero }
    private var presentation: ChatScrollPresentationCallbacks?
    private var attachmentEpoch = UUID()
    private var claim: UInt64?
    private var lease: UUID?
    private weak var attachedBridge: ChatScrollBridge?
    private weak var attachedScroll: NSScrollView?
    private weak var attachedClip: NSClipView?
    private weak var attachedWindow: NSWindow?
    private var dismantled = false

    /// - Input: current presentation callback values or the explicit legacy probe.
    /// - Output: one current owned native registration.
    /// - What: same-scene updates cannot reclaim a superseded lease.
    /// - Dependencies: exact attachment refresh.
    func configure(_ next: ChatScrollPresentationCallbacks?) {
        guard !dismantled else { return }
        if (presentation != nil) != (next != nil) || presentation?.sceneID != next?.sceneID
            || presentation?.owner !== next?.owner || presentation?.mountID != next?.mountID
            || presentation?.hasWorkspaceBridge != next?.hasWorkspaceBridge
            || presentation?.workspaceBridge !== next?.workspaceBridge
            || presentation?.hasExplicitHandle != next?.hasExplicitHandle || presentation?.handle !== next?.handle {
            retireAttachment()
            claim = nil
        }
        presentation = next
        if let next, claim == nil {
            // Allocate on the exact reader's bridge before either native
            // hierarchy's deferred attach. A missing explicit handle fails closed.
            claim = presentationBridge(next)?.reservePresentationClaim()
        }
        refreshAttachment()
    }

    /// - Input: no further updates for this representable.
    /// - Output: stale delayed attach tasks and its own lease invalidated.
    /// - What: never invokes an unowned process detach.
    /// - Dependencies: retireAttachment.
    func invalidate() {
        dismantled = true
        retireAttachment()
        presentation = nil
        claim = nil
    }

    /// - Input: actual reader's configured passive presentation.
    /// - Output: its exact local bridge, explicit direct shared, or nil.
    /// - What: a deallocated/unavailable explicit handle never falls back to shared.
    /// - Dependencies: current weak handle and immutable scene.
    private func presentationBridge(_ presentation: ChatScrollPresentationCallbacks) -> ChatScrollBridge? {
        if presentation.hasExplicitHandle {
            guard let handle = presentation.handle, handle.sceneID == presentation.sceneID else { return nil }
            return handle.nativeBridge
        }
        return presentation.signalBridge
    }

    /// - Input: a change to this exact probe's native hierarchy.
    /// - Output: existing ordinary native registration or explicit legacy attach.
    /// - What: another window's probe can neither replace callbacks nor reattach this one.
    /// - Dependencies: same actual native scroll/clip/window and exact lease.
    private func refreshAttachment() {
        guard !dismantled else { return }
        guard let presentation else {
            if superview != nil { ChatScrollBridge.shared.attach(from: self) }
            return
        }
        guard let bridge = presentationBridge(presentation), let claim,
              let window, let scroll = ChatScrollBridge.ownedScroll(from: self),
              scroll.window === window, scroll.contentView.window === window else {
            if lease != nil { retireAttachment() }
            return
        }
        let clip = scroll.contentView
        if let lease, attachedBridge === bridge, attachedScroll === scroll,
           attachedClip === clip, attachedWindow === window {
            // Refusal means a newer native probe owns this scroll. Do not mint
            // a new lease on an old probe's ordinary layout refresh.
            bridge.updatePresentation(lease: lease, probe: self, scroll: scroll, callbacks: presentation)
            return
        }
        retireAttachment()
        let nextLease = UUID()
        lease = nextLease
        attachedBridge = bridge
        attachedScroll = scroll
        attachedClip = clip
        attachedWindow = window
        if !bridge.attachPresentation(lease: nextLease, claim: claim, probe: self, scroll: scroll, callbacks: presentation),
           lease == nextLease {
            retireAttachment()
        }
    }

    /// - Input: this probe's exact retiring attachment.
    /// - Output: no stale owned observer or deferred attach.
    /// - What: clear local authority before the matching bridge lease teardown.
    /// - Dependencies: exact weak native scroll and lease.
    private func retireAttachment() {
        attachmentEpoch = UUID()
        let oldLease = lease
        let oldBridge = attachedBridge
        let oldScroll = attachedScroll
        lease = nil
        attachedBridge = nil
        attachedScroll = nil
        attachedClip = nil
        attachedWindow = nil
        if let oldLease, let oldBridge, let oldScroll {
            oldBridge.detachPresentation(lease: oldLease, probe: self, scroll: oldScroll)
        }
    }

    /// - Input: actual current probe hierarchy.
    /// - Output: immediate async attachment and the original bounded retry.
    /// - What: a delayed callback from an old native generation cannot reclaim the bridge.
    /// - Dependencies: exact attachment epoch and refreshAttachment.
    private func scheduleAttach() {
        guard !dismantled else { return }
        let expected = attachmentEpoch
        Task { @MainActor [weak self] in
            guard let self, self.attachmentEpoch == expected, !self.dismantled,
                  self.superview != nil else { return }
            self.refreshAttachment()
        }
        Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            guard let self, self.attachmentEpoch == expected, !self.dismantled,
                  self.superview != nil else { return }
            if self.presentation == nil {
                guard ChatScrollBridge.shared.scrollView == nil else { return }
            } else {
                guard self.lease == nil else { return }
            }
            self.refreshAttachment()
        }
    }

    /// - Input: native superview movement.
    /// - Output: exact local attachment refresh or release.
    /// - What: stale deferred work cannot reattach a removed probe.
    /// - Dependencies: NSView and scheduleAttach.
    package override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { retireAttachment() } else { scheduleAttach() }
    }

    /// - Input: native window movement.
    /// - Output: exact local attachment refresh or release.
    /// - What: does not infer another native window from application focus.
    /// - Dependencies: NSView and scheduleAttach.
    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { retireAttachment() } else { scheduleAttach() }
    }
}
