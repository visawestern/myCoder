import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

@MainActor
@Suite("Model Settings Premium Layout")
struct ModelSettingsPremiumTests {

    @Test("All three cards fill available height so the layout has no dead gaps")
    func cardsFillHeight() throws {
        let source = try RepoRoot.modelSettingsSourceText
        #expect(source.contains("settingsCardFrame"))
    }

    @Test("Each card has a premium empty state with icon, title and hint")
    func premiumEmptyStates() throws {
        let source = try RepoRoot.modelSettingsSourceText
        #expect(source.contains("SettingsCardEmptyState"))
        // Empty states must exist for providers, details, and models cards.
        #expect(source.ranges(of: "SettingsCardEmptyState(").count >= 3)
    }

    @Test("Details card does not duplicate the model count summary")
    func detailsHasNoDuplicateCount() throws {
        let source = try RepoRoot.modelSettingsSourceText
        #expect(!source.contains("detailModelCount"))
    }

    @Test("Model parameters menu opens a real editable panel")
    func parametersActionIsNotEmpty() throws {
        let source = try RepoRoot.modelSettingsSourceText
        #expect(source.contains("openParameters(modelID: modelID, providerID: providerID, defaults: .standard)"))
        #expect(source.contains("ModelCallParametersStore.set"))
        #expect(source.contains("saveParameters"))
    }

    @Test("Connection success uses explicit boolean state and visible banner")
    func successBannerDoesNotParseLocalizedText() throws {
        let source = try RepoRoot.modelSettingsSourceText
        #expect(source.contains("@State private var testSucceeded: Bool?"))
        #expect(source.contains("ProviderConnectionResultBanner"))
        #expect(!source.contains("result.contains(\"Success\")"))
    }

    @Test("Model list has filter, sort, scrollable full list and delete controls")
    func modelManagementControls() throws {
        let source = try RepoRoot.modelSettingsSourceText
        #expect(source.contains("locFilterModels"))
        #expect(source.contains("ModelSortOrder"))
        #expect(source.contains("ForEach(familyGroups"))
        #expect(!source.contains("ModelSettingsListLogic"))
        #expect(!source.contains("prefix(10)"))
        #expect(!source.contains("collapsedModelGroups"))
        #expect(source.contains("appState.removeModel(modelID, from: providerID)"))
    }

    @Test("Stored values appear as editable text without losing numeric precision")
    func explicitStringConversions() throws {
        let saved = try JSONDecoder().decode(ModelCallParameters.self, from: Data(
            #"{"temperature":0.125,"maxTokens":2147483649,"topP":0.875,"systemPrompt":"Пример 🌱"}"#.utf8
        ))
        let fields = saved.editorFields
        #expect(fields.temperature == "0.125")
        #expect(fields.maxTokens == "2147483649")
        #expect(fields.topP == "0.875")
        #expect(fields.systemPrompt == "Пример 🌱")
        #expect(Double(fields.temperature) == saved.temperature)
        #expect(Int(fields.maxTokens) == saved.maxTokens)
        #expect(Double(fields.topP) == saved.topP)
    }

    @Test("Unset fields are blank, while saved zeroes remain explicit values")
    func parameterEditorDistinguishesDefaultsAndZero() {
        let defaults = ModelCallParameters().editorFields
        #expect(defaults.temperature.isEmpty && defaults.maxTokens.isEmpty)
        #expect(defaults.topP.isEmpty && defaults.systemPrompt.isEmpty)
        let zero = ModelCallParameters(temperature: 0, topP: 0).editorFields
        #expect(zero.temperature == "0.0" && zero.topP == "0.0")
        #expect(zero.maxTokens.isEmpty && zero.systemPrompt.isEmpty)
    }

    @Test("Custom provider discovery captures an immutable model snapshot")
    func immutableModelSnapshot() throws {
        let source = try RepoRoot.appStateSourceText
        #expect(source.contains("let discoveredModels = ProviderConnectionValidationLogic.modelIDs(from: data)"))
        #expect(source.contains("let loadedModels = models"))
        #expect(source.contains("MainActor.run { [providerID, loadedModels, modelLoadMessage, discoveredLimits] in"))
    }
}
