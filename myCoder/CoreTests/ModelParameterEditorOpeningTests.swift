import Testing
@testable import MyCoderCore
import MyCoderTestSupport

@MainActor
@Suite("Settings parameter editor opening")
struct ModelParameterEditorOpeningTests {
    @Test("The actual open action sets the owner before reading, then replaces all transient values")
    func opensStoredValuesInTheSelectedEditor() {
        do {
            let defaults = OwnedCoreSettingsBytes.make()
            let expected = ModelCallParameters(
                temperature: 0.125, maxTokens: 2_147_483_649, topP: 0.875, systemPrompt: "Пример 🌱"
            )
            let other = ModelCallParameters(temperature: 1.5, maxTokens: 1_024, systemPrompt: "Unrelated")
            ModelCallParametersStore.set(other, for: "previous-model", storage: defaults)
            ModelCallParametersStore.set(other, for: "new-model", storage: defaults)

            var selections: [String] = []
            let target = Fixture()
            target.didSelectProvider = { modelID, providerID in
                selections.append(modelID + "/" + providerID)
                #expect(target.parameterSystemPrompt == "previous prompt")
                // A value published when the new owner is selected must be
                // visible to the real store read following that selection.
                ModelCallParametersStore.set(expected, for: modelID, storage: defaults)
            }
            defer { target.didSelectProvider = nil }
            target.openParameters(modelID: "new-model", providerID: "new-provider", storage: defaults)

            #expect(selections == ["new-model/new-provider"])
            #expect(target.parameterModelID == "new-model" && target.parameterProviderID == "new-provider")
            #expect(target.parameterTemperature == "0.125")
            #expect(target.parameterMaxTokens == "2147483649")
            #expect(target.parameterTopP == "0.875")
            #expect(target.parameterSystemPrompt == "Пример 🌱")
            #expect(target.parameterError == nil)
            #expect(ModelCallParametersStore.parameters(for: "previous-model", storage: defaults) == other)
        }
    }

    @Test("Opening an unset model cannot leave values or errors from the previously edited model")
    func clearsOldFieldsAndErrors() {
        do {
            let defaults = OwnedCoreSettingsBytes.make()
            let other = ModelCallParameters(temperature: 1.5, maxTokens: 1_024, systemPrompt: "Unrelated")
            ModelCallParametersStore.set(other, for: "previous-model", storage: defaults)
            let target = Fixture()

            target.openParameters(modelID: "unset-model", providerID: "different-provider", storage: defaults)

            #expect(target.parameterModelID == "unset-model" && target.parameterProviderID == "different-provider")
            #expect(target.parameterTemperature.isEmpty && target.parameterMaxTokens.isEmpty)
            #expect(target.parameterTopP.isEmpty && target.parameterSystemPrompt.isEmpty)
            #expect(target.parameterError == nil)
            #expect(ModelCallParametersStore.loadAll(storage: defaults) == ["previous-model": other])
        }
    }

    private final class Fixture: ModelParameterEditorOpening {
        var didSelectProvider: ((String, String) -> Void)?
        var parameterModelID = "previous-model"
        var parameterProviderID = "previous-provider" {
            didSet { didSelectProvider?(parameterModelID, parameterProviderID) }
        }
        var parameterTemperature = "1.75"
        var parameterMaxTokens = "1234"
        var parameterTopP = "0.5"
        var parameterSystemPrompt = "previous prompt"
        var parameterError: String? = "previous error"
    }
}
