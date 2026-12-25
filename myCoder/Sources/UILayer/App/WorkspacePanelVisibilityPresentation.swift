import Foundation
import Observation

/// Presentation-only controls. The process primary continues to use the
/// existing LayoutState; secondary scene owners implement the same transitions
/// in memory without changing any persisted preference or action destination.
@MainActor
package protocol WorkspacePanelVisibilityBacking: AnyObject {
    var showGoal: Bool { get set }
    var consoleVisible: Bool { get set }
    var showTerminal: Bool { get set }
    /// - Input: the console presentation control.
    /// - Output: the backing's exclusive pane transition.
    /// - What: toggles or opens the console without performing an action.
    /// - Dependencies: LayoutState.ConsoleActivation.
    func activateConsole(_ control: LayoutState.ConsoleActivation)
}

extension LayoutState: WorkspacePanelVisibilityBacking {}

/// A mounted scene's exclusive right pane and independent bottom terminal.
/// Only the process's primary presentation delegates to its old LayoutState.
/// This state owns no console lines, task, selected chat or operational data.
@MainActor
@Observable
package final class WorkspacePanelVisibilityPresentation: WorkspacePanelVisibilityBacking {
    private enum RightPane {
        case hidden
        case projects
        case console
    }

    package let ownerID: UUID
    private var primaryBacking: (any WorkspacePanelVisibilityBacking)?
    private let reopenBacking: (any WorkspacePanelVisibilityBacking)?
    @ObservationIgnored private weak var registry: WorkspacePanelPresentationRegistry?
    @ObservationIgnored private var attachmentID: UUID?
    @ObservationIgnored private var closedAttachmentID: UUID?
    @ObservationIgnored private var closedPrimaryEpoch: UUID?
    package private(set) var livePresentationID: UUID?
    private var rightPane: RightPane
    private var terminalVisible = false

    package var isPrimaryBacked: Bool { primaryBacking != nil }

    /// - Input: exact scene ID, optional primary backing and a secondary seed.
    /// - Output: a primary delegate or independent in-memory presentation.
    /// - What: a secondary new scene may inherit projects visibility once;
    ///   transient console and terminal visibility always start closed.
    /// - Dependencies: WorkspacePanelVisibilityBacking.
    package init(ownerID: UUID, primaryBacking: (any WorkspacePanelVisibilityBacking)? = nil,
                 initiallyShowingProjects: Bool = false) {
        self.ownerID = ownerID
        self.primaryBacking = primaryBacking
        self.reopenBacking = primaryBacking
        rightPane = initiallyShowingProjects ? .projects : .hidden
    }

    package var showGoal: Bool {
        get { primaryBacking?.showGoal ?? (rightPane == .projects) }
        set {
            if let primaryBacking {
                primaryBacking.showGoal = newValue
                return
            }
            if newValue {
                if rightPane != .projects { rightPane = .projects }
            } else if rightPane == .projects { rightPane = .hidden }
        }
    }

    package var consoleVisible: Bool {
        get { primaryBacking?.consoleVisible ?? (rightPane == .console) }
        set {
            if let primaryBacking {
                primaryBacking.consoleVisible = newValue
                return
            }
            if newValue {
                if rightPane != .console { rightPane = .console }
            } else if rightPane == .console { rightPane = .hidden }
        }
    }

    package var showTerminal: Bool {
        get { primaryBacking?.showTerminal ?? terminalVisible }
        set {
            if let primaryBacking {
                primaryBacking.showTerminal = newValue
                return
            }
            terminalVisible = newValue
        }
    }

    /// - Input: a toolbar click or generation indicator in this scene.
    /// - Output: the same exclusive pane transition as the existing controls.
    /// - What: toolbar toggles only with a selected chat; the indicator only
    ///   opens, even on repeated activation. No operational action is invoked.
    /// - Dependencies: LayoutState.ConsoleActivation.
    package func activateConsole(_ control: LayoutState.ConsoleActivation) {
        if let primaryBacking {
            primaryBacking.activateConsole(control)
            return
        }
        switch control {
        case .toolbar(let hasSelectedChat):
            guard hasSelectedChat else { return }
            consoleVisible.toggle()
        case .generationIndicator:
            consoleVisible = true
        }
    }

    /// - Input: the registry that created this owner.
    /// - Output: none.
    /// - What: allows only this exact primary to release its delegation.
    /// - Dependencies: the passive presentation registry.
    fileprivate func bindRegistry(_ registry: WorkspacePanelPresentationRegistry) {
        self.registry = registry
    }

    /// - Input: a unique native attachment and its current visibility.
    /// - Output: a transient presentation receipt only while visible.
    /// - What: a reattachment is not a close; never claim a new primary.
    /// - Dependencies: the exact attachment ID.
    package func attachWindow(_ id: UUID, visible: Bool) {
        if attachmentID != id {
            attachmentID = id
            // A new native attachment cannot prove a retained closed window
            // reopened. That former primary remains independent.
            closedAttachmentID = nil
            closedPrimaryEpoch = nil
            livePresentationID = visible ? UUID() : nil
        }
    }

    /// - Input: the exact detached native attachment.
    /// - Output: no live presentation receipt, with the primary role unchanged.
    /// - What: ordinary detachment is not a true AppKit close.
    /// - Dependencies: attachment ID.
    package func detachWindow(_ id: UUID) {
        guard attachmentID == id else { return }
        attachmentID = nil
        livePresentationID = nil
    }

    /// - Input: an authoritative will-close from this native attachment.
    /// - Output: a retained owner no longer delegates to the process layout.
    /// - What: snapshot local visibility, then release only this primary.
    /// - Dependencies: exact attachment, registry and primary backing.
    package func closeWindow(_ id: UUID) {
        guard attachmentID == id, closedAttachmentID != id else { return }
        closedAttachmentID = id
        livePresentationID = nil
        if let primaryBacking {
            rightPane = primaryBacking.consoleVisible ? .console : (primaryBacking.showGoal ? .projects : .hidden)
            terminalVisible = primaryBacking.showTerminal
            self.primaryBacking = nil
            closedPrimaryEpoch = registry?.releasePrimary(self)
        }
    }

    /// - Input: exact attached native window visibility or key reopening.
    /// - Output: a fresh presentation receipt when visible.
    /// - What: hiding never releases the primary; only its retained close may
    ///   reacquire if no successor exists. A secondary never gets promoted.
    /// - Dependencies: attachment epoch, registry and original backing.
    package func setWindowVisible(_ visible: Bool, attachmentID id: UUID) {
        guard attachmentID == id else { return }
        guard visible else {
            livePresentationID = nil
            return
        }
        if closedAttachmentID == id {
            closedAttachmentID = nil
            if let epoch = closedPrimaryEpoch {
                closedPrimaryEpoch = nil
                if let reopenBacking, registry?.claimReopenedPrimary(self, after: epoch) == true {
                    primaryBacking = reopenBacking
                }
            }
        }
        if livePresentationID == nil { livePresentationID = UUID() }
    }

    /// - Input: the native attachment epoch offered for action admission.
    /// - Output: true only for this exact currently visible attachment.
    /// - What: a detached, hidden or closed window cannot admit an ordinary action.
    /// - Dependencies: attachment identity and live presentation receipt.
    package func isLiveAttachment(_ id: UUID) -> Bool {
        attachmentID == id && livePresentationID != nil
    }

    /// - Input: optional scene owner and the former direct-mount backing.
    /// - Output: the same backing for a direct mount, or this scene's owner.
    /// - What: ordinary controls never write another scene's visibility.
    /// - Dependencies: WorkspacePanelVisibilityBacking.
    package static func resolved(_ scene: WorkspacePanelVisibilityPresentation?,
                                 fallback: any WorkspacePanelVisibilityBacking) -> any WorkspacePanelVisibilityBacking {
        if let scene { return scene }
        return fallback
    }
}

/// Primary API presentation remains its original process LayoutState. Claim it
/// once for the first retained scene; never promote an already-mounted peer.
@MainActor
package final class WorkspacePanelPresentationRegistry {
    private weak var primary: WorkspacePanelVisibilityPresentation?
    private var primaryEpoch = UUID()

    package init() {}

    /// - Input: unique mounted scene ID and the process primary layout.
    /// - Output: a distinct passive owner, with at most one primary delegate.
    /// - What: an existing secondary retains its state even when the primary
    ///   leaves. A newly mounted scene can claim the released primary backing.
    /// - Dependencies: weak primary ownership and WorkspacePanelVisibilityPresentation.
    package func makeOwner(ownerID: UUID, primaryBacking: any WorkspacePanelVisibilityBacking)
        -> WorkspacePanelVisibilityPresentation {
        if primary == nil {
            let owner = WorkspacePanelVisibilityPresentation(ownerID: ownerID, primaryBacking: primaryBacking)
            owner.bindRegistry(self)
            primary = owner
            primaryEpoch = UUID()
            return owner
        }
        return WorkspacePanelVisibilityPresentation(ownerID: ownerID,
                                                     initiallyShowingProjects: primaryBacking.showGoal)
    }

    /// - Input: the exact owner that lost its primary presentation on close.
    /// - Output: prior claim epoch only if this owner still had the role.
    /// - What: a stale close must never clear a successor.
    /// - Dependencies: owner object identity.
    fileprivate func releasePrimary(_ owner: WorkspacePanelVisibilityPresentation) -> UUID? {
        guard primary === owner else { return nil }
        primary = nil
        return primaryEpoch
    }

    /// - Input: former primary whose same retained window actually reopened and its close epoch.
    /// - Output: whether the unclaimed original role can accept that owner.
    /// - What: an intervening successor invalidates that receipt permanently,
    ///   even if the successor has already closed.
    /// - Dependencies: current weak primary identity and claim epoch.
    fileprivate func claimReopenedPrimary(_ owner: WorkspacePanelVisibilityPresentation, after epoch: UUID) -> Bool {
        guard primary == nil, primaryEpoch == epoch else { return false }
        primary = owner
        primaryEpoch = UUID()
        return true
    }
}
