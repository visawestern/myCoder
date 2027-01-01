import SwiftUI
import MyCoderCore
import MyCoderStorage

/// Exact read-only accepted project graph. The ordinary execution plan above
/// remains itself; this component never writes TaskStep or session_steps.
@MainActor
package struct ReviewedAcceptedProjectPlanView: View {
    let plan: ReviewedAcceptedProjectPlan
    let appearance: PassiveRenderAppearance
    let controlReceipt: MountedControlReceiptPort?
    @State private var expanded = false

    /// - Input: checked persisted project graph, explicit appearance and optional mounted observer.
    /// - Output: real accepted-revision display, not an approval or executor.
    /// - What: show revision ID, counts and actual typed stored nodes/dependencies.
    /// - Dependencies: Storage's exact accepted receipt projection and SwiftUI.
    package init(plan: ReviewedAcceptedProjectPlan, appearance: PassiveRenderAppearance,
                 controlReceipt: MountedControlReceiptPort? = nil) {
        self.plan = plan
        self.appearance = appearance
        self.controlReceipt = controlReceipt
    }

    private var labels: ReviewedAcceptedProjectPlanLabels { .localized(appearance.language) }
    private var reviewLabels: ReviewedStrategyPlanLabels { .localized(appearance.language) }
    private var prefix: String { "strategy.accepted." + plan.revisionID }

    package var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                expanded.toggle()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .interfaceFont(size: 10)
                        .accessibilityHidden(true)
                    Text(verbatim: labels.title).interfaceFont(size: 11, weight: .semibold)
                }.foregroundColor(appearance.color(\.textPrimary))
            }.mountedControlButtonStyle(prefix + ".toggle", port: controlReceipt)
            line(labels.revision + " " + String(plan.version) + ": " + plan.revisionID, id: "revision")
            line(labels.requirements + ": " + String(plan.requirementsCount)
                 + " · " + labels.tasks + ": " + String(plan.nodes.count), id: "counts")
            line(labels.notice, id: "notice")
            if expanded {
                LazyVStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(plan.nodes.enumerated()), id: \.offset) { index, node in
                        nodeRow(node, index: index)
                    }
                }
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.color(\.surface), in: RoundedRectangle(cornerRadius: 5))
    }

    /// - Input: actual stored project task and persisted ordering index.
    /// - Output: complete typed title, status, details, criteria and dependency keys.
    /// - What: keep stored node progress independent from current chat execution.
    /// - Dependencies: exact graph DTO and selected-language labels.
    private func nodeRow(_ node: ReviewedAcceptedProjectPlan.Node, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            line(String(index + 1) + ". " + node.key + ": " + node.title, id: "node.\(index).title")
            line(labels.nodeStatus(node.status), id: "node.\(index).status")
            line(node.detail, id: "node.\(index).detail")
            if let raw = node.unparsedCriteria {
                line(reviewLabels.criteria + ": " + raw, id: "node.\(index).criteria")
            } else if !node.acceptanceCriteria.isEmpty {
                line(reviewLabels.criteria + ":\n" + node.acceptanceCriteria.joined(separator: "\n"), id: "node.\(index).criteria")
            }
            if !node.dependsOn.isEmpty {
                line(reviewLabels.dependencies + ": " + node.dependsOn.joined(separator: ", "), id: "node.\(index).dependencies")
            }
        }
    }

    /// - Input: inert checked graph text or localized label.
    /// - Output: full selectable native text.
    /// - What: no Markdown interpretation or hidden omission from a typed plan node.
    /// - Dependencies: explicit appearance and optional mounted receipt.
    private func line(_ text: String, id: String) -> some View {
        Text(verbatim: text)
            .interfaceFont(size: 10)
            .foregroundColor(appearance.color(\.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .mountedControlReceipt(prefix + "." + id, text: text, port: controlReceipt)
    }
}
