import Foundation

import MyCoderCore
import MyCoderStorage
/// What must happen when the user switches to a model whose context window is
/// smaller than the chat's current context.
///
/// User directive 2026-11-08: the chat must be compacted before it continues
/// with the new model — and the user keeps control: the compaction can be
/// stopped, rolled back, or replaced by choosing another model with a larger
/// window. This file holds the decision only; the UI and the send path apply
/// it.
package enum ModelSwitchCompactionLogic {

    package struct Decision: Equatable, Sendable {
        /// True when the current context does not fit into the new window.
        package let required: Bool
        /// Tokens the chat currently occupies (model-bound history).
        package let usedTokens: Int
        /// Context window of the newly selected model.
        package let limitTokens: Int

        /// How many tokens do not fit. Zero when everything fits — and zero
        /// when the window is unknown: there is nothing to overflow.
        package var overflowTokens: Int {
            limitTokens > 0 ? max(0, usedTokens - limitTokens) : 0
        }
    }

    /// A model and the context window it offers, together with the provider
    /// it lives in.
    ///
    /// The provider is part of the answer: the escape hatch after a model
    /// switch often lives in another provider entirely — a live run showed an
    /// empty list because only the current provider was searched.
    package struct Candidate: Equatable, Sendable {
        package let id: String
        package let window: Int
        package let providerID: String
        package let providerName: String

        /// Stable identity of the choice: the same model id can exist in
        /// several providers, so the model id alone is not enough.
        package var key: String { "\(providerID)::\(id)" }
    }

    /// One provider with the models it offers and their context windows.
    package struct ProviderModels: Equatable, Sendable {
        package struct Model: Equatable, Sendable {
            package let id: String
            package let window: Int

            package init(id: String, window: Int) {
                self.id = id
                self.window = window
            }
        }
        package let providerID: String
        package let providerName: String
        package let models: [Model]

        package init(providerID: String, providerName: String, models: [Model]) {
            self.providerID = providerID
            self.providerName = providerName
            self.models = models
        }
    }

    /// - Input: provider catalogs, existing eligibility checks and window lookup.
    /// - Output: the candidates from every supported provider, grouped as before.
    /// - What: builds the banner's alternatives from eligible models only.
    /// - Dependencies: ProviderModels, candidates(from:).
    package static func catalogCandidates(
        serverProviders: [MimoProviderResponse],
        customProviders: [CustomProvider],
        localProviders: () -> [LocalProviderConfig],
        isProviderEnabled: (String) -> Bool,
        isModelEnabled: (String, String) -> Bool,
        contextWindow: (String, String) -> Int
    ) -> [Candidate] {
        /// - Input: provider identity, display name and advertised models.
        /// - Output: eligible models with context windows, sorted by model ID.
        /// - What: normalizes one catalog before joining the provider groups.
        /// - Dependencies: isModelEnabled, contextWindow.
        func catalog(_ providerID: String, _ name: String, _ modelIDs: [String]) -> ProviderModels {
            let models = modelIDs
                .filter { isModelEnabled(providerID, $0) }
                .sorted()
                .map { ProviderModels.Model(id: $0, window: contextWindow(providerID, $0)) }
            return ProviderModels(providerID: providerID, providerName: name, models: models)
        }

        var catalogs: [ProviderModels] = []
        for provider in serverProviders where isProviderEnabled(provider.id) {
            catalogs.append(catalog(provider.id, provider.name, Array(provider.models.keys)))
        }
        for provider in customProviders where provider.type.supportsDirectAPI && provider.isEnabled {
            catalogs.append(catalog(provider.id, provider.name, provider.models))
        }
        for provider in localProviders() where provider.kind.supportsDirectAPI && provider.isEnabled {
            catalogs.append(catalog(provider.id, provider.displayName, provider.models))
        }
        return candidates(from: catalogs)
    }

    /// Flatten provider catalogs into the candidate list the decision uses.
    /// - Input: `providers` — [ProviderModels]
    /// - Output: [Candidate]
    /// - What: Flatten provider catalogs into the candidate list the decision uses.
    /// - Dependencies: `ProviderModels`, `Candidate`
    package static func candidates(from providers: [ProviderModels]) -> [Candidate] {
        providers.flatMap { provider in
            provider.models.map { model in
                Candidate(
                    id: model.id,
                    window: model.window,
                    providerID: provider.providerID,
                    providerName: provider.providerName
                )
            }
        }
    }

    /// The context fits when it is not larger than the window. An unknown
    /// window (0) never forces a compaction: the host must not destroy the
    /// user's history because a provider reported no metadata.
    /// - Input: `usedTokens` — Int, `limitTokens` — Int
    /// - Output: Decision
    /// - What: The context fits when it is not larger than the window. An unknown window (0) never forces a compaction: the host must not destroy the user's history because a provider reported no metadata.
    /// - Dependencies: `Decision`
    package static func decision(usedTokens: Int, limitTokens: Int) -> Decision {
        let required = limitTokens > 0 && usedTokens > limitTokens
        return Decision(required: required, usedTokens: usedTokens, limitTokens: limitTokens)
    }

    /// Models that can hold the current context without compaction, biggest
    /// window first. These are the escape hatch: switch to one of them and the
    /// chat continues untouched. The list spans every provider — the bigger
    /// window is often not in the current one.
    /// - Input: `usedTokens` — Int, `candidates` — [Candidate]
    /// - Output: [Candidate]
    /// - What: Models that can hold the current context without compaction, biggest window first. These are the escape hatch: switch to one of them and the chat continues untouched. The list spans every provider — the bigger window is often not in the current one.
    /// - Dependencies: `Candidate`
    package static func modelsThatFit(usedTokens: Int, candidates: [Candidate]) -> [Candidate] {
        candidates
            .filter { $0.window > 0 && $0.window >= usedTokens }
            .sorted { lhs, rhs in
                if lhs.window != rhs.window { return lhs.window > rhs.window }
                if lhs.providerName != rhs.providerName { return lhs.providerName < rhs.providerName }
                return lhs.id < rhs.id
            }
    }

    /// How many alternatives the banner offers. The list of models that hold
    /// the context can run into a hundred entries — a menu with a hundred
    /// items is not a choice, so the biggest windows win the places.
    package static let maxAlternatives = 12

    /// Whether a switch into `limitTokens` forces the chat to be compacted.
    ///
    /// An empty `previousModel` means there was no model to switch FROM (the
    /// app restored its selection at launch) — that is not a switch, so the
    /// chat must not be compacted behind the user's back. Point context also
    /// disables this: the next turn recompiles a pack that fits the new
    /// window, so replacing the visible history with a summary would be a
    /// pure loss (owner report 2026-12-03).
    /// - Input: `previousModel` — String, `usedTokens` — Int, `limitTokens` — Int, `isPointContextEnabled` — Bool
    /// - Output: Bool
    /// - What: Whether a switch into `limitTokens` forces the chat to be compacted.
    /// - Dependencies: нет
    package static func requiresCompaction(previousModel: String,
                                   usedTokens: Int,
                                   limitTokens: Int,
                                   isPointContextEnabled: Bool = false) -> Bool {
        guard !previousModel.isEmpty, !isPointContextEnabled else { return false }
        return decision(usedTokens: usedTokens, limitTokens: limitTokens).required
    }

    /// The notice for a model switch — or nil when the chat fits into the new
    /// window and nothing has to happen.
    /// - Input: `previousModel` — String, `newModel` — String, `usedTokens` — Int, `limitTokens` — Int, `candidates` — [Candidate], `sessionID` — String?, `isPointContextEnabled` — Bool
    /// - Output: ModelSwitchCompactionNotice?
    /// - What: The notice for a model switch — or nil when the chat fits into the new window and nothing has to happen.
    /// - Dependencies: `Candidate`, `ModelSwitchCompactionNotice`
    package static func notice(previousModel: String,
                       newModel: String,
                       usedTokens: Int,
                       limitTokens: Int,
                       candidates: [Candidate],
                       sessionID: String?,
                       isPointContextEnabled: Bool = false) -> ModelSwitchCompactionNotice? {
        guard requiresCompaction(
            previousModel: previousModel,
            usedTokens: usedTokens,
            limitTokens: limitTokens,
            isPointContextEnabled: isPointContextEnabled
        ) else { return nil }
        return ModelSwitchCompactionNotice(
            previousModel: previousModel,
            newModel: newModel,
            usedTokens: usedTokens,
            limitTokens: limitTokens,
            phase: .pending,
            alternatives: Array(
                modelsThatFit(usedTokens: usedTokens, candidates: candidates)
                    .prefix(maxAlternatives)
            ),
            summaryMessageID: nil,
            noticeMessageID: nil,
            error: nil,
            sessionID: sessionID
        )
    }

    /// Which messages a rollback removes: the appended note and the appended
    /// summary. Nothing else — the original turns were never dropped from the
    /// feed, only from the model's view.
    /// - Input: `summaryMessageID` — String?, `noticeMessageID` — String?
    /// - Output: [String]
    /// - What: Which messages a rollback removes: the appended note and the appended summary. Nothing else — the original turns were never dropped from the feed, only from the model's view.
    /// - Dependencies: нет
    package static func rollbackTargets(summaryMessageID: String?, noticeMessageID: String?) -> [String] {
        [noticeMessageID, summaryMessageID]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
    }

    /// Phase of the notice after a compaction attempt.
    /// - Input: `outcome` — ConversationCompactionOutcome
    /// - Output: ModelSwitchCompactionNotice.Phase
    /// - What: Phase of the notice after a compaction attempt.
    /// - Dependencies: `ConversationCompactionOutcome`, `ModelSwitchCompactionNotice`, `Phase`
    package static func phase(for outcome: ConversationCompactionOutcome) -> ModelSwitchCompactionNotice.Phase {
        switch outcome {
        case .compacted: return .compacted
        case .cancelled: return .cancelled
        case .failed, .unsupported, .nothingToCompact: return .failed
        }
    }

    /// The chat must not continue while its own compaction is still running:
    /// the turn would be built from a history that is about to be replaced.
    ///
    /// A stopped or failed compaction does NOT block the send — the user
    /// explicitly took over, and the banner keeps the warning visible.
    /// - Input: `phase` — ModelSwitchCompactionNotice.Phase
    /// - Output: Bool
    /// - What: The chat must not continue while its own compaction is still running: the turn would be built from a history that is about to be replaced.
    /// - Dependencies: `ModelSwitchCompactionNotice`, `Phase`
    package static func blocksSend(phase: ModelSwitchCompactionNotice.Phase) -> Bool {
        phase == .pending || phase == .running
    }
}
