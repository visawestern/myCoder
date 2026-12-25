import AppKit
import Foundation
import SwiftUI

/// A passive, zero-size window attachment. It observes only the exact native
/// window hosting this scene owner. Active window routing and registration
/// remain exclusively in AppWindowRegistration.
@MainActor
package struct WorkspacePanelVisibilityWindowAttachment: NSViewRepresentable {
    private let owner: WorkspacePanelVisibilityPresentation
    private let selection: WorkspaceSceneSelectionPresentation?
    private let admissionRegistry: WorkspaceSceneActionAdmissionRegistry?
    private let stateOwner: AnyObject?

    /// - Input: the scene panel owner and optional ordinary scene selection/state.
    /// - Output: passive attachment configuration, never an action destination.
    /// - What: direct fixture mounts can keep only their visibility owner.
    /// - Dependencies: exact scene holders.
    package init(owner: WorkspacePanelVisibilityPresentation,
                 selection: WorkspaceSceneSelectionPresentation? = nil,
                 admissionRegistry: WorkspaceSceneActionAdmissionRegistry? = nil, stateOwner: AnyObject? = nil) {
        self.owner = owner
        self.selection = selection
        self.admissionRegistry = admissionRegistry
        self.stateOwner = stateOwner
    }

    /// - Input: representable context.
    /// - Output: a passive native attachment view.
    /// - What: binds the exact owner before native window attachment.
    /// - Dependencies: PanelVisibilityAttachmentView.
    package func makeNSView(context: Context) -> NSView {
        let view = PanelVisibilityAttachmentView()
        view.bind(owner, selection: selection, admissionRegistry: admissionRegistry, stateOwner: stateOwner)
        return view
    }

    /// - Input: mounted native attachment and representable context.
    /// - Output: none.
    /// - What: rebinds a replacement owner without churning the same attachment.
    /// - Dependencies: PanelVisibilityAttachmentView.bind.
    package func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? PanelVisibilityAttachmentView)?.bind(owner, selection: selection, admissionRegistry: admissionRegistry, stateOwner: stateOwner)
    }

    /// - Input: old view and empty coordinator.
    /// - Output: none.
    /// - What: revokes its transient presentation receipt, not the primary role.
    /// - Dependencies: PanelVisibilityAttachmentView.unbind.
    package static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? PanelVisibilityAttachmentView)?.unbind()
    }
}

@MainActor
private final class PanelVisibilityAttachmentView: NSView {
    private weak var owner: WorkspacePanelVisibilityPresentation?
    private weak var selection: WorkspaceSceneSelectionPresentation?
    private weak var admissionRegistry: WorkspaceSceneActionAdmissionRegistry?
    private weak var stateOwner: AnyObject?
    private weak var attachedWindow: NSWindow?
    private var attachmentID: UUID?
    private var visibility: NSKeyValueObservation?

    /// - Input: exact scene presentation owner and optional ordinary selection/state.
    /// - Output: none.
    /// - What: detaches obsolete observations before replacing any owner.
    /// - Dependencies: detachAttachment, synchronizeWindow.
    func bind(_ owner: WorkspacePanelVisibilityPresentation, selection: WorkspaceSceneSelectionPresentation?,
              admissionRegistry: WorkspaceSceneActionAdmissionRegistry?, stateOwner: AnyObject?) {
        if self.owner !== owner || self.selection !== selection
            || self.admissionRegistry !== admissionRegistry || self.stateOwner !== stateOwner {
            detachAttachment()
            self.owner = owner
            self.selection = selection
            self.admissionRegistry = admissionRegistry
            self.stateOwner = stateOwner
        }
        synchronizeWindow()
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: removes this native attachment but does not simulate a close.
    /// - Dependencies: detachAttachment.
    func unbind() {
        detachAttachment()
        owner = nil
        selection = nil
        admissionRegistry = nil
        stateOwner = nil
    }

    /// - Input: AppKit's native attachment transition.
    /// - Output: none.
    /// - What: follows exactly the hosting window as views mount and detach.
    /// - Dependencies: NSView, synchronizeWindow.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        synchronizeWindow()
    }

    /// - Input: current native view attachment.
    /// - Output: at most one current owner/window attachment epoch.
    /// - What: installs per-window close, key and visibility observations.
    /// - Dependencies: NSWindow notifications and KVO.
    private func synchronizeWindow() {
        guard attachedWindow !== window || (window == nil && attachmentID != nil) else { return }
        detachAttachment()
        guard let window, let owner else { return }
        let id = UUID()
        attachedWindow = window
        attachmentID = id
        owner.attachWindow(id, visible: window.isVisible)
        if let admissionRegistry, let stateOwner, let selection {
            admissionRegistry.attach(window: window, attachment: self, stateOwner: stateOwner,
                                     selection: selection, panel: owner, attachmentID: id)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed(_:)),
                                               name: NSWindow.willCloseNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        visibility = window.observe(\.isVisible, options: [.new]) { [weak self] observed, change in
            guard let visible = change.newValue else { return }
            MainActor.assumeIsolated {
                guard let self, self.attachmentID == id, observed === self.attachedWindow,
                      observed === self.window, observed.isVisible == visible else { return }
                self.owner?.setWindowVisible(visible, attachmentID: id)
            }
        }
    }

    /// - Input: native close notification from the attached window.
    /// - Output: none.
    /// - What: releases only this owner's role on a real AppKit close.
    /// - Dependencies: exact window and attachment identity.
    @objc private func windowClosed(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === attachedWindow,
              closed === window, let attachmentID else { return }
        owner?.closeWindow(attachmentID)
    }

    /// - Input: native key notification from the attached window.
    /// - Output: none.
    /// - What: an actual retained reopen may issue a fresh presentation receipt.
    /// - Dependencies: exact window and attachment identity.
    @objc private func windowBecameKey(_ notification: Notification) {
        guard let key = notification.object as? NSWindow, key === attachedWindow,
              key === window, key.isKeyWindow, key.isVisible, let attachmentID else { return }
        owner?.setWindowVisible(true, attachmentID: attachmentID)
    }

    /// - Input: none.
    /// - Output: no observers or transient receipt for this attachment.
    /// - What: invalidates old callbacks, not another owner's visibility.
    /// - Dependencies: NotificationCenter and exact attachment ID.
    private func detachAttachment() {
        visibility = nil
        if let attachedWindow {
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification,
                                                       object: attachedWindow)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification,
                                                       object: attachedWindow)
        }
        if let attachmentID {
            if let attachedWindow {
                admissionRegistry?.detach(window: attachedWindow, attachmentID: attachmentID)
            }
            owner?.detachWindow(attachmentID)
        }
        attachedWindow = nil
        attachmentID = nil
    }
}
