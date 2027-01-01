import SwiftUI
import MyCoderCore
import MyCoderStorage

/// A refresh signal carries only exact project identity, prepared generation and opaque epoch.
/// In particular it has no originating task, proposal, report or graph receipt.
package enum SharedProjectPlanRefreshLogic {
    package struct Entry: Sendable {
        let owner: OrdinaryStoredHistoryOwner
        let generation: DatabaseStartupReadReceipt
        let epoch: UUID

        package init(owner: OrdinaryStoredHistoryOwner, generation: DatabaseStartupReadReceipt, epoch: UUID) {
            self.owner = owner
            self.generation = generation
            self.epoch = epoch
        }
    }

    /// - Input: current exact registered project root and prepared DB, plus committed refresh signals.
    /// - Output: stable opaque project epochs for every same-project sibling.
    /// - What: ignore other projects, byte aliases and retired databases; never transfer proposal provenance.
    /// - Dependencies: byte-sensitive project keys and captured DB generation.
    package static func epochs(root: String, generation: DatabaseStartupReadReceipt, entries: [Entry]) -> [UUID] {
        let matching = entries.filter {
            $0.generation == generation && $0.owner.storedDirectory.utf8.elementsEqual(root.utf8)
                && $0.owner.storedProjectID.utf8.elementsEqual(root.utf8)
        }
        return Set(matching.map(\.epoch)).sorted { $0.uuidString < $1.uuidString }
    }
}

/// The actual shared versioned project checklist at read time.
/// No original proposal/worker data or mutation capability is present in the DTO.
@MainActor
package struct SharedActiveProjectPlanView: View {
    let plan: SharedActiveProjectPlanSnapshot
    let appearance: PassiveRenderAppearance
    let controlReceipt: MountedControlReceiptPort?
    @State private var expanded = false

    package init(plan: SharedActiveProjectPlanSnapshot, appearance: PassiveRenderAppearance,
                 controlReceipt: MountedControlReceiptPort? = nil) {
        self.plan = plan
        self.appearance = appearance
        self.controlReceipt = controlReceipt
    }

    private var labels: SharedActiveProjectPlanLabels { .localized(appearance.language) }
    private var reviewLabels: ReviewedStrategyPlanLabels { .localized(appearance.language) }
    private var acceptedLabels: ReviewedAcceptedProjectPlanLabels { .localized(appearance.language) }
    private var prefix: String { "strategy.shared." + (plan.revisionID ?? "none") }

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
            if let id = plan.revisionID, let version = plan.version {
                line(labels.revision + " " + String(version) + ": " + id, id: "revision")
                line(acceptedLabels.tasks + ": " + String(plan.items.count), id: "count")
            }
            line(labels.notice, id: "notice")
            if let provenance = provenanceText { line(provenance, id: "provenance") }
            if plan.items.isEmpty, plan.revisionID != nil {
                line(labels.undecomposed, id: "undecomposed")
            }
            if expanded {
                LazyVStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(plan.items.enumerated()), id: \.offset) { index, item in
                        VStack(alignment: .leading, spacing: 3) {
                            line(String(index + 1) + ". " + item.id + ": " + item.title, id: "node.\(index).title")
                            let status = item.status == "running" ? "▶ " + labels.running : acceptedLabels.nodeStatus(item.status)
                            line(status, id: "node.\(index).status")
                            if !item.acceptanceCriteria.isEmpty {
                                line(reviewLabels.criteria + ":\n" + item.acceptanceCriteria.joined(separator: "\n"),
                                     id: "node.\(index).criteria")
                            }
                            if !item.dependsOn.isEmpty {
                                line(reviewLabels.dependencies + ": " + item.dependsOn.joined(separator: ", "),
                                     id: "node.\(index).dependencies")
                            }
                        }
                    }
                }
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.color(\.surface), in: RoundedRectangle(cornerRadius: 5))
    }

    private var provenanceText: String? {
        switch plan.provenance {
        case .noRevision, .currentRevision: nil
        case .acceptedReceiptMatched: labels.matched
        case .acceptedGraphChanged: labels.changed
        case .acceptedReceiptUnavailable: labels.receiptUnavailable
        }
    }

    /// - Input: real stored text or an explicit localized label.
    /// - Output: full selectable text with actual mounted receipt, never a model instruction.
    /// - What: keep current graph content independent from this chat's own execution steps.
    /// - Dependencies: explicit selected appearance and SwiftUI.
    private func line(_ text: String, id: String) -> some View {
        Text(verbatim: text)
            .interfaceFont(size: 10)
            .foregroundColor(appearance.color(\.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .mountedControlReceipt(prefix + "." + id, text: text, port: controlReceipt)
    }
}

/// Select the current graph from both independently read snapshots.
/// The originating accepted receipt alone is never a current-graph fallback.
@MainActor
package struct ReviewedPlanGraphPresentation: View {
    let proposals: ReviewedStrategyPlanSnapshot?
    let shared: SharedActiveProjectPlanSnapshot?
    let expectedReceipt: StrategyPlanAcceptanceReceipt?
    let acceptanceStorage: LocalCommandStorageStamp?
    let sharedUnavailable: Bool
    let appearance: PassiveRenderAppearance
    let controlReceipt: MountedControlReceiptPort?

    package init(proposals: ReviewedStrategyPlanSnapshot?, shared: SharedActiveProjectPlanSnapshot?,
        expectedReceipt: StrategyPlanAcceptanceReceipt?, acceptanceStorage: LocalCommandStorageStamp?,
        sharedUnavailable: Bool, appearance: PassiveRenderAppearance, controlReceipt: MountedControlReceiptPort? = nil) {
        self.proposals = proposals
        self.shared = shared
        self.expectedReceipt = expectedReceipt
        self.acceptanceStorage = acceptanceStorage
        self.sharedUnavailable = sharedUnavailable
        self.appearance = appearance
        self.controlReceipt = controlReceipt
    }

    package var body: some View {
        let accepted = acceptedForCurrentRead
        VStack(alignment: .leading, spacing: 6) {
            if let accepted {
                ReviewedAcceptedProjectPlanView(plan: accepted, appearance: appearance, controlReceipt: controlReceipt)
            } else if !sharedUnavailable, let shared, shared.revisionID != nil {
                SharedActiveProjectPlanView(plan: shared, appearance: appearance, controlReceipt: controlReceipt)
            }
            if sharedUnavailable {
                notice(SharedActiveProjectPlanLabels.localized(appearance.language).unavailable, id: "shared-unavailable")
            }
            if accepted == nil, expectedReceipt != nil, proposals != nil {
                notice(ReviewedAcceptedProjectPlanLabels.localized(appearance.language).unavailable, id: "accepted-unavailable")
            }
        }
    }

    /// - Input: two actual independently returned read snapshots and optional original commit publication.
    /// - Output: accepted-current graph only if the later shared read actually confirms that revision.
    /// - What: no reactivation of historical accepted data when the shared read fails or was unavailable.
    /// - Dependencies: exact owner/storage/revision identity and verified current graph receipt.
    private var acceptedForCurrentRead: ReviewedAcceptedProjectPlan? {
        guard !sharedUnavailable, let shared, let proposals, let accepted = proposals.acceptedPlan,
              expectedReceipt.map({ accepted.matches($0) && proposals.storage == acceptanceStorage }) ?? true,
              shared.owner == proposals.owner, shared.storage == proposals.storage,
              shared.revisionID?.utf8.elementsEqual(accepted.revisionID.utf8) == true,
              shared.version == accepted.version, shared.provenance == .acceptedReceiptMatched
        else { return nil }
        return accepted
    }

    /// - Input: localized current-read availability label and stable control identity.
    /// - Output: read-only visible text with a mounted receipt when requested.
    /// - What: report unavailable or historical proof without displaying an unverified active graph.
    /// - Dependencies: explicit appearance and SwiftUI mounted control receipt.
    private func notice(_ text: String, id: String) -> some View {
        Text(verbatim: text)
            .interfaceFont(size: 10)
            .foregroundColor(appearance.color(\.textMuted))
            .fixedSize(horizontal: false, vertical: true)
            .mountedControlReceipt("strategy.graph." + id, text: text, port: controlReceipt)
    }
}
