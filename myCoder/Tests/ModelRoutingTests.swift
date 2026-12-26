import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Покрытие маршрутизации модели: роли и их описания, назначения и полнота,
/// режимы, store (chat override vs project default), разрешитель цепочки и
/// короткая метка composer'а.
///
/// Входы: изолированный дом UserDefaults (store инъецируемый) и AppState в
/// своём доме; сеть не используется.
/// Выходы: проверенные метки, сохранение/чтение конфигураций и ошибки
/// разрешения.
@MainActor
@Suite("Маршрутизация модели — роли, store, разрешение")
struct ModelRoutingTests {

    private func makeStore() -> ModelRoutingStore {
        ModelRoutingStore(defaults: TestDefaults("routing"))
    }

    private func assignment(_ provider: String, _ model: String) -> ModelAssignment {
        ModelAssignment(providerID: provider, modelID: model)
    }

    private func config(_ mode: ModelRoutingMode,
                        _ assignments: [ModelRole: ModelAssignment] = [:]) -> ModelRoutingConfiguration {
        ModelRoutingConfiguration(mode: mode, assignments: assignments)
    }

    // MARK: - роли

    @Test("ModelRole: все роли с именами и описаниями")
    func roles() {
        #expect(ModelRole.allCases.count == 10)
        for role in ModelRole.allCases {
            #expect(!role.displayName.isEmpty)
            #expect(!role.roleDescription.isEmpty)
            #expect(role.id == role.rawValue)
        }
        #expect(ModelRole(rawValue: "dispatch") == .dispatch)
        #expect(ModelRole(rawValue: "nope") == nil)
    }

    @Test("ModelRoutingMode: оба режима и rawValue")
    func modes() {
        #expect(ModelRoutingMode.allCases == [.single, .perRole])
    }

    // MARK: - назначения

    @Test("ModelAssignment: обрезка пробелов и полнота")
    func assignments() {
        let trimmed = ModelAssignment(providerID: "  p1  ", modelID: "  m1  ")
        #expect(trimmed.providerID == "p1")
        #expect(trimmed.modelID == "m1")
        #expect(trimmed.isComplete)

        #expect(!ModelAssignment(providerID: "", modelID: "m1").isComplete)
        #expect(!ModelAssignment(providerID: "p1", modelID: "").isComplete)
    }

    @Test("ModelRoutingConfiguration: счётчик ролей и смена режима")
    func configurationCounts() {
        let empty = config(.single)
        #expect(empty.configuredRoleCount == 0)

        let configured = config(.perRole, [
            .planning: assignment("p1", "m1"),
            .review: assignment("p2", "m2"),
            .dispatch: assignment("", "m3")  // неполный не считается
        ])
        #expect(configured.configuredRoleCount == 2)

        // Смена режима сохраняет назначения ролей.
        let back = configured.changingMode(to: .single)
        #expect(back.mode == .single)
        #expect(back.assignments.count == 3)
    }

    // MARK: - store

    @Test("ModelRoutingStore: project default и chat override")
    func storeScopes() throws {
        let store = makeStore()
        let root = "/tmp/routing-project-\(UUID().uuidString.prefix(6))"
        let sessionID = "chat-\(UUID().uuidString.prefix(6))"

        #expect(store.configuration(projectRoot: root, sessionID: sessionID) == nil)

        let project = config(.single, [.execution: assignment("p1", "m1")])
        store.saveProject(project, projectRoot: root)
        #expect(store.configuration(projectRoot: root, sessionID: sessionID) == project)
        #expect(store.projectConfiguration(projectRoot: root) == project)

        let chat = config(.perRole, [.planning: assignment("p2", "m2")])
        store.saveChat(chat, sessionID: sessionID)
        // Chat override выигрывает project default.
        #expect(store.configuration(projectRoot: root, sessionID: sessionID) == chat)
        #expect(store.projectConfiguration(projectRoot: root) == project)

        // clearChat открывает project default снова.
        store.clearChat(sessionID: sessionID)
        #expect(store.chatConfiguration(sessionID: sessionID) == nil)
        #expect(store.configuration(projectRoot: root, sessionID: sessionID) == project)
    }

    @Test("ModelRoutingStore: пустые идентификаторы — записи нет")
    func storeEmptyIdentifiers() {
        let store = makeStore()
        store.saveProject(config(.single), projectRoot: "   ")
        store.saveChat(config(.single), sessionID: "")
        #expect(store.configuration(projectRoot: "/tmp/x", sessionID: " ") == nil)
        #expect(store.configuration(projectRoot: "", sessionID: nil) == nil)
    }

    // MARK: - resolver

    @Test("ModelRouteResolver: назначение по роли и валидация")
    func resolver() {
        let primary = assignment("p0", "m0")
        let single = ModelRouteResolver(configuration: config(.single), primary: primary)
        // Single-режим всегда отдаёт primary для любой роли.
        for role in ModelRole.allCases {
            #expect(single.assignment(for: role) == primary)
        }
        #expect(single.usesMultipleProviders == false)

        let configured = config(.perRole, [
            .planning: assignment("p1", "m1"),
            .review: assignment("", "m2")  // неполное
        ])
        let resolver = ModelRouteResolver(configuration: configured, primary: primary)
        #expect(resolver.assignment(for: .planning)?.modelID == "m1")
        // Неполное назначение роли возвращается как есть (не primary).
        #expect(resolver.assignment(for: .review)?.isComplete == false)
        #expect(resolver.assignment(for: .dispatch) == primary)
        #expect(resolver.usesMultipleProviders)

        // Валидация: полное назначение проходит, неполное — ошибка роли.
        guard let target = try? resolver.validatedAssignment(for: .planning) else {
            Issue.record("validated assignment unexpectedly failed")
            return
        }
        #expect(target.modelID == "m1")
        do {
            _ = try resolver.validatedAssignment(for: .review)
            Issue.record("incomplete assignment unexpectedly validated")
        } catch let error as ModelRoutingError {
            #expect(error == ModelRoutingError.missingAssignment(role: .review))
        } catch {
            Issue.record("wrong error type: \(error)")
        }

        // Валидация против каталога: модель неизвестна → ошибка.
        do {
            _ = try ModelRouteResolver.validate(assignment("p1", "ghost"),
                                                role: .planning,
                                                availableModels: ["p1": ["m1"]])
            Issue.record("unknown model unexpectedly validated")
        } catch let error as ModelRoutingError {
            #expect(error == ModelRoutingError.unavailableModel(role: .planning,
                                                               modelID: "ghost"))
        } catch {
            Issue.record("wrong error type: \(error)")
        }
    }

    @Test("ModelRoutingError: описания непустые")
    func errors() {
        let cases: [ModelRoutingError] = [
            .missingAssignment(role: .planning),
            .unavailableProvider(providerID: "p1"),
            .unavailableModel(role: .review, modelID: "m9"),
            .visionUnavailable,
            .imagesUnsupported(role: .vision, modelID: "m1")
        ]
        for error in cases {
            #expect(error.errorDescription?.isEmpty == false)
        }
    }

    // MARK: - AppState labels

    @Test("modelRoutingShortLabel: единая и маршруты")
    func shortLabel() {
        let state = AppState(defaults: TestDefaults("routing-label"))
        state.modelRoutingConfiguration = config(.single)
        #expect(state.appLanguage == .english)
        #expect(state.modelRoutingShortLabel().hasPrefix("Single: "))
        state.updateSettings { $0.language = AppLanguage.russian.rawValue }
        #expect(state.modelRoutingShortLabel().hasPrefix("Единая: "))

        state.modelRoutingConfiguration = config(.perRole, [
            .planning: assignment("p1", "m1"),
            .execution: assignment("p1", "m2")
        ])
        // S12: счётчик — роли цепочки с моделью (своей или основной) из всей цепочки.
        let roles = TurnRouteGraph.build(agentMode: state.agentMode).initialRoles
        let ready = ModelRoutingPanelLogic.readyRoleCount(
            configuration: state.modelRoutingConfiguration,
            primary: state.primaryModelAssignment(),
            roles: roles
        )
        #expect(ready >= 2)
        #expect(state.modelRoutingShortLabel() == "Маршруты: \(ready)/\(roles.count)")
        state.updateSettings { $0.language = AppLanguage.english.rawValue }
        #expect(state.modelRoutingShortLabel() == "Routes: \(ready)/\(roles.count)")
    }

    @Test("saveModelRouting: область чата и проекта")
    func saveFromAppState() throws {
        let defaults = TestDefaults("routing-scope-save")
        let state = AppState(defaults: defaults)
        let store = ModelRoutingStore(defaults: defaults)

        state.modelRoutingConfiguration = config(.single, [.execution: assignment("p1", "m1")])

        // По умолчанию — область проекта.
        state.saveModelRouting(projectRoot: "/tmp/routing-save-x", sessionID: nil)
        #expect(store.projectConfiguration(projectRoot: "/tmp/routing-save-x") != nil)

        // Область чата переключается флагом.
        state.modelRoutingScopeIsChat = true
        let before = state.modelRoutingRevision
        state.saveModelRouting(projectRoot: "/tmp/routing-save-x", sessionID: "chat-1")
        #expect(store.chatConfiguration(sessionID: "chat-1") != nil)
        #expect(state.modelRoutingRevision == before + 1)
    }
}