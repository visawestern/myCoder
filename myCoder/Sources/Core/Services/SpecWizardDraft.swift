import Foundation

/// Ordered wizard phases. `ready` means the specification and its atomic
/// decomposition exist; it does not depend on any implementation work.
package enum SpecWizardStep: String, Codable, CaseIterable {
    case setup
    case interview
    case specification
    case decomposition
    case ready

    package var rank: Int {
        switch self {
        case .setup: return 0
        case .interview: return 1
        case .specification: return 2
        case .decomposition: return 3
        case .ready: return 4
        }
    }
}

/// Persisted state of the project spec wizard. Stored inside the project's own
/// database (`project_metadata`) so it travels with the project and survives
/// restarts. Long-form data (turns, revisions, nodes) lives in the dedicated
/// `spec_*` tables; this draft is the small, frequently written gate state.
package struct SpecWizardDraft: Codable, Equatable {
    package enum Status: String, Codable {
        case draft
        case forced
        case complete
    }

    package var status: Status = .draft
    package var goal: String = ""
    package var stack: String = ""
    package var constraints: String = ""
    package var plannerModel: String = ""
    package var coderModel: String = ""
    /// Provider that owns the selected model. Stored separately because model
    /// ids are not unique across providers and routing must not depend on the
    /// app-wide selection. Empty in drafts written before the field existed.
    package var plannerProviderID: String = ""
    package var coderProviderID: String = ""
    package var interviewComplete: Bool = false
    package var specVersion: Int = 0
    package var decompositionNodeCount: Int = 0
    /// The step the user is looking at. Persisted, so a restart restores the
    /// exact position — including a deliberate return to an earlier step.
    /// `nil` in drafts written before this field existed.
    package var activeStep: SpecWizardStep?
    package var updatedAt: TimeInterval = 0

    package init(status: Status = .draft,
         goal: String = "",
         stack: String = "",
         constraints: String = "",
         plannerModel: String = "",
         coderModel: String = "",
         plannerProviderID: String = "",
         coderProviderID: String = "",
         interviewComplete: Bool = false,
         specVersion: Int = 0,
         decompositionNodeCount: Int = 0,
         activeStep: SpecWizardStep? = nil,
         updatedAt: TimeInterval = 0) {
        self.status = status
        self.goal = goal
        self.stack = stack
        self.constraints = constraints
        self.plannerModel = plannerModel
        self.coderModel = coderModel
        self.plannerProviderID = plannerProviderID
        self.coderProviderID = coderProviderID
        self.interviewComplete = interviewComplete
        self.specVersion = specVersion
        self.decompositionNodeCount = decompositionNodeCount
        self.activeStep = activeStep
        self.updatedAt = updatedAt
    }

    /// Forward-compatible decoding: drafts written before a field existed must
    /// keep opening. The gate state is too important to strand on a decode
    /// failure after an app update.
    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try container.decodeIfPresent(Status.self, forKey: .status) ?? .draft
        goal = try container.decodeIfPresent(String.self, forKey: .goal) ?? ""
        stack = try container.decodeIfPresent(String.self, forKey: .stack) ?? ""
        constraints = try container.decodeIfPresent(String.self, forKey: .constraints) ?? ""
        plannerModel = try container.decodeIfPresent(String.self, forKey: .plannerModel) ?? ""
        coderModel = try container.decodeIfPresent(String.self, forKey: .coderModel) ?? ""
        plannerProviderID = try container.decodeIfPresent(String.self, forKey: .plannerProviderID) ?? ""
        coderProviderID = try container.decodeIfPresent(String.self, forKey: .coderProviderID) ?? ""
        interviewComplete = try container.decodeIfPresent(Bool.self, forKey: .interviewComplete) ?? false
        specVersion = try container.decodeIfPresent(Int.self, forKey: .specVersion) ?? 0
        decompositionNodeCount = try container.decodeIfPresent(Int.self, forKey: .decompositionNodeCount) ?? 0
        activeStep = (try? container.decodeIfPresent(SpecWizardStep.self, forKey: .activeStep)) ?? nil
        updatedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0
    }

    package var hasModels: Bool {
        !plannerModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !coderModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    package var hasBrief: Bool {
        !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !stack.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The furthest phase the stored data unlocks. Navigation never goes past
    /// it, so a stale position can neither skip a phase nor unlock chat.
    package var furthestStep: SpecWizardStep {
        if status != .draft { return .ready }
        guard hasModels, hasBrief else { return .setup }
        guard interviewComplete else { return .interview }
        guard specVersion > 0 else { return .specification }
        guard decompositionNodeCount > 0 else { return .decomposition }
        return .ready
    }

    /// Where the wizard actually renders: the persisted position, clamped to
    /// what the data unlocks. A draft without a stored position opens at the
    /// furthest reached step (the behaviour before `activeStep` existed).
    package var visibleStep: SpecWizardStep {
        let furthest = furthestStep
        guard let active = activeStep, active.rank <= furthest.rank else { return furthest }
        return active
    }

    /// Data-derived progress. Kept as the public "how far has this project
    /// got" value used by the checklist; the view uses `visibleStep`.
    package var step: SpecWizardStep { furthestStep }

    package var isEmpty: Bool {
        goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && stack.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && constraints.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Checklist shown on the right side of the wizard. Every item is driven by
/// real draft data or by an explicit implementation phase — nothing is faked.
package enum SpecWizardChecklistLogic {
    package enum ItemID: String, CaseIterable {
        case models
        case brief
        case interview
        case specification
        case decomposition
    }

    package enum ItemState: Equatable {
        case done
        case pending
        case upcoming
    }

    package struct Item: Identifiable, Equatable {
        package let id: ItemID
        package let state: ItemState

        package init(id: ItemID, state: ItemState) {
            self.id = id
            self.state = state
        }
    }

    /// - Input: `draft` — черновик визарда.
    /// - Output: пункты прогресса с состояниями done/pending/upcoming.
    /// - What: собирает шаги моделей, брифа, интервью и фаз.
    /// - Dependencies: `Item`, `phaseItem`.
    package static func items(for draft: SpecWizardDraft) -> [Item] {
        let step = draft.step
        return [
            Item(id: .models, state: draft.hasModels ? .done : .pending),
            Item(id: .brief, state: draft.hasBrief ? .done : .pending),
            phaseItem(id: .interview,
                      done: draft.interviewComplete,
                      available: step.rank >= SpecWizardStep.interview.rank),
            phaseItem(id: .specification,
                      done: draft.specVersion > 0,
                      available: step.rank >= SpecWizardStep.specification.rank),
            phaseItem(id: .decomposition,
                      done: draft.decompositionNodeCount > 0,
                      available: step.rank >= SpecWizardStep.decomposition.rank)
        ]
    }

    /// - Input: id, флаги done/available.
    /// - Output: пункт с состоянием done/pending/upcoming.
    /// - What: единая логика состояний фазы.
    /// - Dependencies: `Item`.
    private static func phaseItem(id: ItemID, done: Bool, available: Bool) -> Item {
        Item(id: id, state: done ? .done : (available ? .pending : .upcoming))
    }

    /// The step a checklist row opens. Model and brief rows share the setup
    /// step because they are edited on the same screen.
    /// - Input: `id` — ItemID
    /// - Output: SpecWizardStep
    /// - What: The step a checklist row opens. Model and brief rows share the setup step because they are edited on the same screen.
    /// - Dependencies: `ItemID`, `SpecWizardStep`
    package static func step(for id: ItemID) -> SpecWizardStep {
        switch id {
        case .models, .brief: return .setup
        case .interview: return .interview
        case .specification: return .specification
        case .decomposition: return .decomposition
        }
    }

    /// A row is clickable as soon as its phase is reachable. Returning to a
    /// finished phase is allowed — that is the whole point of navigation.
    /// - Input: `id` — ItemID, `draft` — SpecWizardDraft
    /// - Output: Bool
    /// - What: A row is clickable as soon as its phase is reachable. Returning to a finished phase is allowed — that is the whole point of navigation.
    /// - Dependencies: `ItemID`, `SpecWizardDraft`
    package static func isNavigable(_ id: ItemID, in draft: SpecWizardDraft) -> Bool {
        items(for: draft).first(where: { $0.id == id })?.state != .upcoming
    }

    /// All five phases count. Upcoming phases contribute zero rather than
    /// being silently removed from the denominator (which made earlier
    /// progress jump to 100% before the spec existed).
    /// - Input: `draft` — SpecWizardDraft
    /// - Output: Double
    /// - What: All five phases count. Upcoming phases contribute zero rather than being silently removed from the denominator (which made earlier progress jump to 100% before the spec existed).
    /// - Dependencies: `SpecWizardDraft`
    package static func progress(for draft: SpecWizardDraft) -> Double {
        let all = items(for: draft)
        let done = all.filter { $0.state == .done }.count
        return Double(done) / Double(all.count)
    }

    /// - Input: `draft`.
    /// - Output: true, если все пункты done.
    /// - What: завершать визард можно только при полном прогрессе.
    /// - Dependencies: `items(for:)`.
    package static func canFinish(_ draft: SpecWizardDraft) -> Bool {
        items(for: draft).allSatisfy { $0.state == .done }
    }
}
