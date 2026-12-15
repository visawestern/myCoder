import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие SpecWizardModelCatalog: построение групп, поиск опции,
/// обрезка нероутируемой выборки.
@MainActor
@Suite("SpecWizardModelCatalog — группы/опции/прунинг")
struct SpecWizardModelCatalogTests {

    private func customProvider(
        id: String = "c1",
        name: String = "Custom A",
        isEnabled: Bool = true,
        acpEnabled: Bool = false,
        models: [String] = ["z-model", "a-model"]
    ) -> CustomProvider {
        CustomProvider(id: id, name: name, type: .openAI,
                       baseURL: "https://api.example.com/v1", apiKey: "",
                       isEnabled: isEnabled, models: models,
                       acpEnabled: acpEnabled)
    }

    private func localProvider(
        id: String = "l1",
        kind: LocalProviderKind = .ollama,
        isEnabled: Bool = true,
        models: [String] = ["local-b", "local-a"]
    ) -> LocalProviderConfig {
        LocalProviderConfig(id: id, kind: kind, name: nil,
                            host: "127.0.0.1", port: kind.defaultPort,
                            isEnabled: isEnabled, models: models,
                            username: "", openCodeProviderID: "opencode")
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "spec-wizard-catalog-\(UUID().uuidString)")!
    }

    @Test("groups: custom+local, сортировка, фильтр disabled/acp")
    func groupsBuildsAndSorts() {
        let defaults = makeDefaults()
        let groups = SpecWizardModelCatalog.groups(
            serverProviders: [],
            customProviders: [
                customProvider(),
                customProvider(id: "c-disabled", name: "Disabled", isEnabled: false),
                customProvider(id: "c-acp", name: "ACP", acpEnabled: true),
            ],
            localProviders: [
                localProvider(),
                localProvider(id: "l-disabled", isEnabled: false),
            ],
            defaults: defaults)
        // Только включённые custom (без ACP) и local.
        #expect(groups.count == 2)
        let custom = try! #require(groups.first { $0.providerID == "c1" })
        #expect(custom.providerName == "Custom A")
        #expect(custom.source == .custom)
        // Модели отсортированы.
        #expect(custom.models.map(\.modelID) == ["a-model", "z-model"])
        let local = try! #require(groups.first { $0.providerID == "l1" })
        #expect(local.source == .local)
        #expect(local.models.map(\.modelID) == ["local-a", "local-b"])
        // displayName/id.
        #expect(custom.models.first?.id == "c1\u{1F}a-model")
        #expect(custom.models.first?.displayName == "a-model")
    }

    @Test("groups: пустые модели → группы нет")
    func groupsSkipsEmptyModels() {
        let defaults = makeDefaults()
        let groups = SpecWizardModelCatalog.groups(
            serverProviders: [],
            customProviders: [customProvider(models: ["  "])],
            localProviders: [],
            defaults: defaults)
        #expect(groups.isEmpty)
    }

    @Test("option: точный матч, fallback по modelID, отсутствие")
    func optionLookup() {
        let defaults = makeDefaults()
        let groups = SpecWizardModelCatalog.groups(
            serverProviders: [],
            customProviders: [customProvider()],
            localProviders: [localProvider()],
            defaults: defaults)
        let exact = SpecWizardModelCatalog.option(
            providerID: "c1", modelID: "a-model", in: groups)
        #expect(exact?.providerID == "c1")
        let fallback = SpecWizardModelCatalog.option(
            providerID: "", modelID: "local-a", in: groups)
        #expect(fallback?.providerID == "l1")
        #expect(SpecWizardModelCatalog.option(
            providerID: "c1", modelID: "ghost", in: groups) == nil)
        #expect(SpecWizardModelCatalog.option(
            providerID: "ghost", modelID: "a-model", in: groups) == nil)
        #expect(SpecWizardModelCatalog.option(
            providerID: "", modelID: "ghost", in: groups) == nil)
    }

    @Test("pruneUnroutableSelection: сброс при отсутствии, сохранение при наличии")
    func pruneSelection() {
        let defaults = makeDefaults()
        let groups = SpecWizardModelCatalog.groups(
            serverProviders: [],
            customProviders: [customProvider()],
            localProviders: [],
            defaults: defaults)
        var providerID = "c1"
        var modelID = "a-model"
        SpecWizardModelCatalog.pruneUnroutableSelection(
            providerID: &providerID, modelID: &modelID, groups: groups)
        #expect(providerID == "c1")
        #expect(modelID == "a-model")
        var p2 = "c1"
        var m2 = "ghost"
        SpecWizardModelCatalog.pruneUnroutableSelection(
            providerID: &p2, modelID: &m2, groups: groups)
        #expect(p2 == "")
        #expect(m2 == "")
        // Пустой providerID не трогается.
        var p3 = ""
        var m3 = "a-model"
        SpecWizardModelCatalog.pruneUnroutableSelection(
            providerID: &p3, modelID: &m3, groups: groups)
        #expect(m3 == "a-model")
    }
}
