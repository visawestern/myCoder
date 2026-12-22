import Foundation

extension AppState {
    /// Every model the user can switch to, with the provider it belongs to
    /// and its context window.
    ///
    /// The escape hatch after a model switch spans providers: the model with a
    /// larger window is often not in the current provider at all — a live run
    /// showed an empty list because only the current provider was searched.
    ///
    /// Providers and models the user switched off are left out: they are not
    /// a way out. Web providers are left out as well — they keep the history
    /// on the server and report no context window, so offering them would be
    /// a guess.
    package var modelSwitchCompactionCandidates: [ModelSwitchCompactionLogic.Candidate] {
        ModelSwitchCompactionLogic.catalogCandidates(
            serverProviders: serverProviders,
            customProviders: customProviders,
            localProviders: { LocalProviderLogic.load(defaults: self.defaults) },
            isProviderEnabled: { self.isProviderEnabled($0) },
            isModelEnabled: { self.isModelEnabled(providerID: $0, modelID: $1) },
            contextWindow: { providerID, modelID in
                ModelCapabilityLogic.effectiveContextWindow(
                    for: modelID, in: self.serverProviders, providerID: providerID)
            }
        )
    }
}
