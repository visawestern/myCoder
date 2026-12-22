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
        parameterModelID = modelID
        parameterProviderID = providerID
        let fields = ModelCallParametersStore.parameters(for: modelID, defaults: defaults).editorFields
        parameterTemperature = fields.temperature
        parameterMaxTokens = fields.maxTokens
        parameterTopP = fields.topP
        parameterSystemPrompt = fields.systemPrompt
        parameterError = nil
    }
}
