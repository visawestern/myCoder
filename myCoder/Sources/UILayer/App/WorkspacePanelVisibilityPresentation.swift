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
    private let primaryBacking: (any WorkspacePanelVisibilityBacking)?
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
            primary = owner
            return owner
        }
        return WorkspacePanelVisibilityPresentation(ownerID: ownerID,
                                                     initiallyShowingProjects: primaryBacking.showGoal)
    }
}
