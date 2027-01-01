import Foundation

/// The actual settings action updates these existing form fields in place.
@MainActor
package protocol ModelParameterEditorOpening {
    var parameterModelID: String { get nonmutating set }
    var parameterProviderID: String { get nonmutating set }
    var parameterTemperature: String { get nonmutating set }
    var parameterMaxTokens: String { get nonmutating set }
    var parameterTopP: String { get nonmutating set }
    var parameterSystemPrompt: String { get nonmutating set }
    var parameterError: String? { get nonmutating set }
}

extension ModelParameterEditorOpening {
    /// - Input: selected model/provider and the parameter store's defaults domain.
    /// - Output: none; updates the existing editor's transient fields.
    /// - What: selects the target, loads only its model's values, clears stale errors.
    /// - Dependencies: `ModelCallParametersStore`, `ModelCallParameters.editorFields`.
    package func openParameters(
        modelID: String,
        providerID: String,
        defaults: UserDefaults
    ) {
        openParameters(modelID: modelID, providerID: providerID, storage: .userDefaults(defaults))
    }

    /// - Input: selected model/provider and explicit parameter bytes.
    /// - Output: none; updates the existing editor.
    /// - What: keep owner selection before the same real model lookup and replace all transient fields.
    /// - Dependencies: ModelCallParametersStore and ModelCallParameters.editorFields.
    package func openParameters(
        modelID: String,
        providerID: String,
        storage: RawSettingsDataAccess
    ) {
        parameterModelID = modelID
        parameterProviderID = providerID
        let fields = ModelCallParametersStore.parameters(for: modelID, storage: storage).editorFields
        parameterTemperature = fields.temperature
        parameterMaxTokens = fields.maxTokens
        parameterTopP = fields.topP
        parameterSystemPrompt = fields.systemPrompt
        parameterError = nil
    }
}
