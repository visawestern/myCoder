import Foundation

package enum RightPanelLayout {
    /// Horizontal+vertical inset every right-panel section applies at its
    /// root. One shared value so headers, cards and empty states line up
    /// across sections; the «Цель» section used to miss it entirely and its
    /// content touched the panel edge (found by the user 2026-11-21).
    package static let sectionInset: CGFloat = 16

    package static let changesIcon = "doc.text"
    package static let branchIcon = "arrow.triangle.branch"
    package static let commitIcon = "arrow.up.to.line.circle"
    package static let panelMenuIcon = "ellipsis"
    package static let panelExpandIcon = "arrow.up.left.and.arrow.down.right"
    package static let branchChevronIcon = "chevron.down"
    package static let commitMenuIcon = "ellipsis"

    package static let stepInProgressIcon = "arrow.right"
    package static let stepWaitingIcon = "circle"
    package static let completedHeaderIcon = "chevron.up"
    package static let waitingHeaderIcon = "chevron.down"

    package static let subagentsIcon = "person.2"
    package static let subagentRunningIcon = "arrow.right"
    package static let subagentDoneIcon = "checkmark"
    package static let subagentFailedIcon = "xmark"
}

package enum RightPanelProgressDisplay {
    package static let visibleWaitingLimit = 2

    package static func completedSteps(_ steps: [TaskStep]) -> [TaskStep] {
        steps.filter { $0.status == .completed }
    }

    package static func inProgressSteps(_ steps: [TaskStep]) -> [TaskStep] {
        steps.filter { $0.status == .inProgress }
    }

    package static func waitingSteps(_ steps: [TaskStep]) -> [TaskStep] {
        steps.filter { $0.status == .waiting }
    }

    package static func inlineWaitingSteps(_ steps: [TaskStep]) -> [TaskStep] {
        Array(waitingSteps(steps).prefix(visibleWaitingLimit))
    }

    package static func collapsedWaitingCount(_ steps: [TaskStep]) -> Int {
        max(0, waitingSteps(steps).count - visibleWaitingLimit)
    }
}
