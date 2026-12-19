import Foundation

import MyCoderCore

/// Запрос к модели роли маршрута с записью узла в журнал (книга, п. 3.1):
/// сводка истории и планировщик контекста идут на модель своей роли, узел
/// журналируется и при успехе, и при ошибке. Запрос живёт в Services; вью
/// даёт снимок настроек и запись в журнал.
package struct RoleJournaledRequest: Sendable {
    private let role: ModelRole
    private let configuration: ModelRoutingConfiguration
    private let primary: ModelAssignment
    private let context: RoleTransportContext
    private let availableModels: [String: [String]]
    private let sessionID: String?
    /// Что роль получила на вход (для журнала): «conversation-summary» и т.п.
    private let inputArtifact: String
    private let journal: @MainActor @Sendable (TurnRouteJournalEntry) -> Void

    /// - Input: роль, снимок маршрутизации (настройки, основная модель,
    ///   контекст транспорта, каталог), чат, метка входа и журнал.
    /// - Output: запрос роли.
    /// - What: хранит всё, что нужно запросу вне главного актора.
    /// - Dependencies: `RoleTransportResolver.availableModels`.
    package init(role: ModelRole, configuration: ModelRoutingConfiguration, primary: ModelAssignment,
                 context: RoleTransportContext, sessionID: String?, inputArtifact: String,
                 journal: @escaping @MainActor @Sendable (TurnRouteJournalEntry) -> Void) {
        self.role = role
        self.configuration = configuration
        self.primary = primary
        self.context = context
        self.availableModels = RoleTransportResolver.availableModels(context: context)
        self.sessionID = sessionID
        self.inputArtifact = inputArtifact
        self.journal = journal
    }

    /// - Input: текст запроса.
    /// - Output: ответ модели роли.
    /// - What: проверяет назначение роли (непригодное — ошибка, без тихой
    ///   подмены модели), отправляет запрос и пишет узел в журнал.
    /// - Dependencies: `ModelRouteResolver`, `RoleRequestExecutor`.
    package func send(_ prompt: String) async throws -> String {
        let resolver = ModelRouteResolver(configuration: configuration, primary: primary)
        let assignment = try resolver.validatedAssignment(for: role, availableModels: availableModels)
        let startedAt = Date()
        do {
            let result = try await RoleRequestExecutor(context: context)
                .send(role: role, assignment: assignment, input: prompt)
            await journal(entry(assignment: assignment, startedAt: startedAt, finishedAt: Date(),
                                result: result, error: nil))
            return result.text
        } catch {
            await journal(entry(assignment: assignment, startedAt: startedAt, finishedAt: nil,
                                result: nil, error: error.localizedDescription))
            throw error
        }
    }

    /// - Input: назначение, время, итог или ошибка.
    /// - Output: запись журнала маршрута.
    /// - What: один формат узла для успеха и ошибки.
    /// - Dependencies: `TurnRouteJournalEntry`.
    private func entry(assignment: ModelAssignment, startedAt: Date, finishedAt: Date?,
                       result: ModelRoleResult?, error: String?) -> TurnRouteJournalEntry {
        TurnRouteJournalEntry(
            id: UUID().uuidString, sessionID: sessionID, role: role, assignment: assignment,
            startedAt: startedAt, finishedAt: finishedAt, inputArtifacts: [inputArtifact],
            result: result?.text, usage: result?.usage, rawResponses: result?.rawResponses, error: error)
    }
}
