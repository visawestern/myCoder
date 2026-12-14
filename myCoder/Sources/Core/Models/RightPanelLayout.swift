import Foundation

public enum RightPanelLayout {
    /// Horizontal+vertical inset every right-panel section applies at its
    /// root. One shared value so headers, cards and empty states line up
    /// across sections; the «Цель» section used to miss it entirely and its
    /// content touched the panel edge (found by the user 2026-11-21).
    public static let sectionInset: CGFloat = 16

    public static let changesIcon = "doc.text"
    public static let branchIcon = "arrow.triangle.branch"
    public static let commitIcon = "arrow.up.to.line.circle"
    public static let panelMenuIcon = "ellipsis"
    public static let panelExpandIcon = "arrow.up.left.and.arrow.down.right"
    public static let branchChevronIcon = "chevron.down"
    public static let commitMenuIcon = "ellipsis"

    public static let stepInProgressIcon = "arrow.right"
    public static let stepWaitingIcon = "circle"
    public static let completedHeaderIcon = "chevron.up"
    public static let waitingHeaderIcon = "chevron.down"

    public static let subagentsIcon = "person.2"
    public static let subagentRunningIcon = "arrow.right"
    public static let subagentDoneIcon = "checkmark"
    public static let subagentFailedIcon = "xmark"
}

public enum RightPanelProgressDisplay {
    public static let visibleWaitingLimit = 2

    public static func completedSteps(_ steps: [TaskStep]) -> [TaskStep] {
        steps.filter { $0.status == .completed }
    }

    public static func inProgressSteps(_ steps: [TaskStep]) -> [TaskStep] {
        steps.filter { $0.status == .inProgress }
    }

    public static func waitingSteps(_ steps: [TaskStep]) -> [TaskStep] {
        steps.filter { $0.status == .waiting }
    }

    public static func inlineWaitingSteps(_ steps: [TaskStep]) -> [TaskStep] {
        Array(waitingSteps(steps).prefix(visibleWaitingLimit))
    }

    public static func collapsedWaitingCount(_ steps: [TaskStep]) -> Int {
        max(0, waitingSteps(steps).count - visibleWaitingLimit)
    }
}
