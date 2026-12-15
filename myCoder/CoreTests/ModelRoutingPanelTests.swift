import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

/// S12 (owner 2026-12-12): панель маршрутизации — имя провайдера вместо
/// UUID, счётчик «Маршруты: готово/всего», поиск модели, скрытие
/// провайдера и модели в тулбаре при маршрутах по ролям, русские тексты.
@Suite("Model routing panel")
struct ModelRoutingPanelTests {
    private let uuid = "7DC717F1-8570-4B2C-9E61-3C0D2A4F5B11"

    /// - Input: UUID-провайдер с именем и без. - Output: проверки.
    /// - What: в цепочке видно имя, а не UUID. - Dependencies: `ModelRoutingPanelLogic`.
    @Test("Provider name replaces the raw UUID")
    func providerName() {
        let names = [uuid: "LM Studio"]
        let assignment = ModelAssignment(providerID: uuid, modelID: "qwen/qwen4-35b-a3b")
        #expect(ModelRoutingPanelLogic.assignmentLabel(assignment, names: names) == "LM Studio · qwen/qwen4-35b-a3b")
        #expect(ModelRoutingPanelLogic.providerName(uuid, names: [:]) == "7DC717F1")
        #expect(ModelRoutingPanelLogic.providerName("openrouter", names: [:]) == "openrouter")
        #expect(ModelRoutingPanelLogic.assignmentLabel(ModelAssignment(providerID: "", modelID: ""), names: names) == "")
    }

    /// - Input: маршруты без своих назначений и полная основная модель.
    /// - Output: все роли цепочки готовы.
    /// - What: прежний ярлык показывал «Маршруты: 0». - Dependencies: `readyRoleCount`.
    @Test("Roles on the main model count as ready")
    func readyCountsFallback() {
        let roles = TurnRouteGraph.build(agentMode: .build).initialRoles
        let primary = ModelAssignment(providerID: uuid, modelID: "m")
        let config = ModelRoutingConfiguration(mode: .perRole)
        #expect(ModelRoutingPanelLogic.readyRoleCount(configuration: config, primary: primary, roles: roles) == roles.count)
        let empty = ModelAssignment(providerID: "", modelID: "")
        let one = ModelRoutingConfiguration(mode: .perRole, assignments: [.execution: primary])
        #expect(ModelRoutingPanelLogic.readyRoleCount(configuration: one, primary: empty, roles: roles) == 1)
        #expect(ModelRoutingLabelLogic.perRole(ready: 6, total: 6) == "Маршруты: 6/6")
        #expect(ModelRoutingLabelLogic.perRole(ready: 2, total: 0) == "Маршруты: 2")
    }

    /// - Input: каталог двух провайдеров и строки поиска.
    /// - Output: группы, отсортированные по имени, с подходящими моделями.
    /// - What: поиск в выборе модели роли. - Dependencies: `filteredCatalog`.
    @Test("Model search filters by model and provider name")
    func search() {
        let available = [uuid: ["qwen/qwen4-35b-a3b", "llama-3"], "openai": ["gpt-5", "gpt-5-mini"], "empty": []]
        let names = [uuid: "LM Studio", "openai": "OpenAI"]
        let all = ModelRoutingPanelLogic.filteredCatalog(available, names: names, query: "")
        #expect(all.map(\.providerID) == [uuid, "openai"])
        let qwen = ModelRoutingPanelLogic.filteredCatalog(available, names: names, query: "QWEN")
        #expect(qwen == [ModelRoutingPanelLogic.CatalogGroup(providerID: uuid, models: ["qwen/qwen4-35b-a3b"])])
        let byProvider = ModelRoutingPanelLogic.filteredCatalog(available, names: names, query: "openai")
        #expect(byProvider.first?.models == ["gpt-5", "gpt-5-mini"])
        #expect(ModelRoutingPanelLogic.filteredCatalog(available, names: names, query: "zzz").isEmpty)
    }

    /// - Input: исходник тулбара. - Output: проверки.
    /// - What: в маршрутах по ролям провайдер, модель, параметры и вариант скрыты.
    /// - Dependencies: `RepoRoot.sourceText`.
    @Test("Toolbar hides provider and model in per-role mode")
    func toolbarHidesSelectors() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/InputControls.swift")
        #expect(source.contains("modelRoutingConfiguration.mode == .perRole"))
        #expect(source.contains("if !routesPerRole {\n                ProviderSelectorMenu()"))
        #expect(source.contains("showsParametersButton && !routesPerRole"))
        #expect(source.contains("showsVariantMenu && !routesPerRole"))
    }

    /// - Input: исходник панели. - Output: проверки.
    /// - What: нет вложенных меню со всеми моделями и нет описаний под ролями.
    /// - Dependencies: `RepoRoot.sourceText`.
    @Test("Panel has no eager per-role model menus or description text")
    func panelIsLazy() throws {
        let menu = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/ModelRoutingMenu.swift")
        #expect(!menu.contains("Menu(providerID)"))
        #expect(!menu.contains("roleDescription"))
        #expect(menu.contains("ModelRoutingRolePicker("))
        let picker = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/ModelRoutingRolePicker.swift")
        #expect(picker.contains("LazyVStack"))
    }

    /// - Input: роли и темы карточек. - Output: проверки.
    /// - What: у каждой роли есть иконка, три строки и русский перевод.
    /// - Dependencies: `ModelRoutingInfoTopic`, `LocalizationRuntime`.
    @Test("Every role has an info card translated to Russian")
    func infoCards() {
        for role in ModelRole.allCases {
            let topic = ModelRoutingInfoTopic.role(role)
            #expect(!topic.symbol.isEmpty)
            #expect(topic.lines.count == 3)
            for line in topic.lines {
                #expect(LocalizationRuntime.t(line.text, language: .russian) != line.text)
            }
            #expect(LocalizationRuntime.t(role.displayName, language: .russian) != role.displayName)
        }
        for topic in [ModelRoutingInfoTopic.mode, .scope, .chain, .journal] {
            #expect(!topic.lines.isEmpty)
            for line in topic.lines {
                #expect(LocalizationRuntime.t(line.text, language: .russian) != line.text)
            }
        }
    }
}
