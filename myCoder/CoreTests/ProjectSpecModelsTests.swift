import Foundation
import Testing
@testable import MyCoderCore

/// Покрытие `ProjectSpecModels`: файл — чистые DTO спека (10 структур со
/// синтезированными memberwise init'ами, каждый считается функцией/регионом
/// покрытия) + `ProjectSpecStoreError` с `LocalizedError`. Тест инстанцирует
/// все типы и матчит каждый кейс ошибки, фиксируя форму персистентного слоя
/// спека.
@Suite("ProjectSpecModels — DTO спека и ошибки store")
struct ProjectSpecModelsTests {

    @Test("ProjectSpecSettings: полный набор полей")
    func specSettings() throws {
        let full = ProjectSpecSettings(
            projectID: "p1",
            plannerProviderID: "prov", plannerModelID: "planner-m",
            coderProviderID: "coderprov", coderModelID: "coder-m",
            status: "drafting", currentStep: "brief",
            briefGoal: "Цель", briefStack: "Swift", briefConstraints: "≤600 строк",
            createdAt: 100, updatedAt: 200, completedAt: 300)
        #expect(full.projectID == "p1")
        #expect(full.plannerProviderID == "prov")
        #expect(full.completedAt == 300)

        // Опциональные поля nil + completedAt nil.
        let bare = ProjectSpecSettings(
            projectID: "p2", status: "new", currentStep: "start",
            createdAt: 1, updatedAt: 2, completedAt: nil)
        #expect(bare.plannerProviderID == nil)
        #expect(bare.briefStack == nil)
        #expect(bare.completedAt == nil)
        #expect(full != bare, "Equatable различает наборы полей")
    }

    @Test("ProjectSpecChecklistItem: itemKey/detail/sortOrder")
    func checklistItem() throws {
        let full = ProjectSpecChecklistItem(
            id: "i1", projectID: "p1", itemKey: "goals", title: "Цели",
            state: "done", detail: "подробности", sortOrder: 3, updatedAt: 50)
        #expect(full.state == "done")
        #expect(full.detail == "подробности")
        let bare = ProjectSpecChecklistItem(
            id: "i2", projectID: "p1", itemKey: "stack", title: "Стэк",
            state: "todo", detail: nil, sortOrder: 1, updatedAt: 10)
        #expect(bare.detail == nil)
        #expect(full != bare)
    }

    @Test("ProjectSpecTurn: роль/контент/JSON подсказок")
    func specTurn() throws {
        let full = ProjectSpecTurn(
            id: "t1", projectID: "p1", role: "user", content: "вопрос",
            suggestedAnswersJSON: #"["да","нет"]"#, sequence: 1, createdAt: 10)
        #expect(full.role == "user")
        #expect(full.suggestedAnswersJSON == #"["да","нет"]"#)
        let bare = ProjectSpecTurn(
            id: "t2", projectID: "p1", role: "assistant", content: "ответ",
            suggestedAnswersJSON: nil, sequence: 2, createdAt: 20)
        #expect(bare.suggestedAnswersJSON == nil)
        #expect(full != bare)
    }

    @Test("ProjectSpecRevision: версия/markdown/summary/parent")
    func specRevision() throws {
        let full = ProjectSpecRevision(
            id: "r1", projectID: "p1", version: 2, contentMarkdown: "# Spec",
            summary: "кратко", source: "planner", parentRevisionID: "r0",
            createdAt: 100)
        #expect(full.version == 2)
        #expect(full.parentRevisionID == "r0")
        let bare = ProjectSpecRevision(
            id: "r2", projectID: "p1", version: 1, contentMarkdown: "черновик",
            summary: nil, source: "coder", parentRevisionID: nil, createdAt: 50)
        #expect(bare.parentRevisionID == nil)
        #expect(full != bare)
    }

    @Test("ProjectSpecRequirement: приоритет/статус/критерии")
    func specRequirement() throws {
        let full = ProjectSpecRequirement(
            id: "q1", projectID: "p1", revisionID: "r1", externalKey: "FR-1",
            title: "Логин", description: "Пользователь входит",
            priority: "must", status: "done",
            acceptanceCriteriaJSON: #"["works"]"#, createdAt: 10, updatedAt: 20)
        #expect(full.priority == "must")
        #expect(full.status == "done")
        let bare = ProjectSpecRequirement(
            id: "q2", projectID: "p1", revisionID: "r1", externalKey: "FR-2",
            title: "Логаут", description: "Пользователь выходит",
            priority: "could", status: "todo",
            acceptanceCriteriaJSON: nil, createdAt: 5, updatedAt: 6)
        #expect(bare.acceptanceCriteriaJSON == nil)
        #expect(full != bare)
    }

    @Test("ProjectSpecNode: kind/status/критерии приёмки")
    func specNode() throws {
        let full = ProjectSpecNode(
            id: "n1", projectID: "p1", revisionID: "r1", externalKey: "N-1",
            title: "Узел", description: "описание", kind: "feature",
            status: "done", sortOrder: 1,
            acceptanceCriteriaJSON: #"[{"test":"unit"}]"#, createdAt: 10, updatedAt: 20)
        #expect(full.kind == "feature")
        #expect(full.sortOrder == 1)
        let bare = ProjectSpecNode(
            id: "n2", projectID: "p1", revisionID: "r1", externalKey: "N-2",
            title: "Узел2", description: "", kind: "task",
            status: "todo", sortOrder: 2, acceptanceCriteriaJSON: nil,
            createdAt: 5, updatedAt: 6)
        #expect(bare.acceptanceCriteriaJSON == nil)
        #expect(full != bare)
    }

    @Test("ProjectSpecEdge и ProjectSpecHistoryEntry")
    func specEdgeAndHistory() throws {
        let edge = ProjectSpecEdge(
            id: "e1", projectID: "p1", fromNodeID: "n1", toNodeID: "n2",
            kind: "depends_on", createdAt: 10)
        #expect(edge.fromNodeID == "n1")
        #expect(edge.kind == "depends_on")

        let fullHistory = ProjectSpecHistoryEntry(
            id: "h1", projectID: "p1", entityType: "node", entityID: "n1",
            action: "created", payloadJSON: #"{"key":"val"}"#,
            actor: "planner", createdAt: 10)
        #expect(fullHistory.action == "created")
        #expect(fullHistory.payloadJSON == #"{"key":"val"}"#)
        let bareHistory = ProjectSpecHistoryEntry(
            id: "h2", projectID: "p1", entityType: "requirement",
            entityID: "q1", action: "updated", payloadJSON: nil,
            actor: "coder", createdAt: 20)
        #expect(bareHistory.payloadJSON == nil)
        #expect(fullHistory != bareHistory)
    }

    @Test("ProjectSpecNodeSession: связь узел↔сессия")
    func specNodeSession() throws {
        let full = ProjectSpecNodeSession(
            id: "ns1", projectID: "p1", nodeID: "n1", sessionID: "s1",
            state: "active", createdAt: 10, updatedAt: 20)
        #expect(full.state == "active")
        #expect(full.sessionID == "s1")
        let bare = ProjectSpecNodeSession(
            id: "ns2", projectID: "p1", nodeID: "n1", sessionID: "s2",
            state: "done", createdAt: 5, updatedAt: 6)
        #expect(full != bare)
    }

    @Test("ProjectSpecStoreError: unknownNode +LocalizedError")
    func storeError() throws {
        let error = ProjectSpecStoreError.unknownNode("n42")
        // Каждый case матчится и несёт человеческое описание.
        switch error {
        case .unknownNode(let id):
            #expect(id == "n42")
        }
        #expect(error.errorDescription == "Decomposition edge references unknown node n42")
        // Equatable различает кейсы по payload.
        #expect(error == ProjectSpecStoreError.unknownNode("n42"))
        #expect(error != ProjectSpecStoreError.unknownNode("other"))
    }
}