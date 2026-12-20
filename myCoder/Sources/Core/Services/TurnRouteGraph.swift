import Foundation

/// Provider-reported token usage for one routed role request.
package struct ModelRoleUsage: Codable, Equatable, Sendable {
    package var inputTokens: Int?
    package var outputTokens: Int?

    package init(inputTokens: Int? = nil, outputTokens: Int? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }

}

/// Actual result of one role request, including raw response evidence.
package struct ModelRoleResult: Equatable, Sendable {
    package var text: String
    package var reasoning: String?
    package var usage: ModelRoleUsage?
    package var rawResponses: [String]?
    /// Причина завершения последнего ответа API, в том числе обрыв по лимиту.
    package var finishReason: String?

    package init(text: String, reasoning: String? = nil, usage: ModelRoleUsage? = nil,
                 rawResponses: [String]? = nil, finishReason: String? = nil) {
        self.text = text
        self.reasoning = reasoning
        self.usage = usage
        self.rawResponses = rawResponses
        self.finishReason = finishReason
    }

}

/// One persisted node of the executed route graph.
package struct TurnRouteJournalEntry: Codable, Equatable, Sendable {
    package var id: String
    package var sessionID: String?
    package var role: ModelRole
    package var assignment: ModelAssignment
    package var startedAt: Date
    package var finishedAt: Date?
    package var inputArtifacts: [String]
    package var result: String?
    package var usage: ModelRoleUsage?
    package var rawResponses: [String]?
    package var error: String?

    package init(id: String, sessionID: String? = nil, role: ModelRole, assignment: ModelAssignment, startedAt: Date, finishedAt: Date? = nil, inputArtifacts: [String], result: String? = nil, usage: ModelRoleUsage? = nil, rawResponses: [String]? = nil, error: String? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.role = role
        self.assignment = assignment
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.inputArtifacts = inputArtifacts
        self.result = result
        self.usage = usage
        self.rawResponses = rawResponses
        self.error = error
    }

    /// Whether this node reached a real provider response.
    package var isCompleted: Bool { error == nil && finishedAt != nil }
}

/// Terminal graph outcome after every node that actually ran.
package enum TurnRouteOutcome: Equatable, Sendable {
    case completed
    case reviewLimitReached
    /// The graph stopped on a real error; `entries` still journal every node
    /// that ran, including the failed one.
    case failed
}

/// Report shown in the routing panel; it never claims an unexecuted node.
package struct TurnRouteReport: Equatable, Sendable {
    package var entries: [TurnRouteJournalEntry]
    package var finalText: String?
    package var outcome: TurnRouteOutcome

    package init(entries: [TurnRouteJournalEntry], finalText: String?, outcome: TurnRouteOutcome) {
        self.entries = entries
        self.finalText = finalText
        self.outcome = outcome
    }

    /// Distinct providers really contacted during the turn.
    package var usedProviderIDs: [String] {
        Array(Set(entries.map(\.assignment.providerID))).sorted()
    }
}

/// Full evidence of one graph run: the report (journal even on failure) and
/// the error that stopped it, if any. Exactly one of `error`/`finalText`
/// semantics applies: `error != nil` means the graph did not finish.
package struct TurnRouteRunOutcome: Sendable {
    package var report: TurnRouteReport
    package var error: Error?

    package init(report: TurnRouteReport, error: Error? = nil) {
        self.report = report
        self.error = error
    }

}

/// Conditional directed graph of role nodes for one send.
package struct TurnRouteGraph: Equatable, Sendable {
    package var initialRoles: [ModelRole]
    package var maxReviewCycles: Int
    package var requiresVisionFallback: Bool

    package init(initialRoles: [ModelRole], maxReviewCycles: Int, requiresVisionFallback: Bool) {
        self.initialRoles = initialRoles
        self.maxReviewCycles = maxReviewCycles
        self.requiresVisionFallback = requiresVisionFallback
    }

    /// Builds the minimum honest chain for a mode and attachment shape.
    ///
    /// Вход: режим агента, наличие изображений, известную vision-capability
    /// основной модели, лимит циклов ревью, выключенные владельцем роли.
    /// Выход: граф ролей; обязательные роли режима (`mandatoryRoles`) и
    /// нужный vision-узел остаются даже выключенными.
    /// Зависимости: `AgentMode`, `ModelRole`.
    /// - Input: `agentMode` — AgentMode, `hasImages` — Bool, `mainSupportsVision` — Bool?, `maxReviewCycles` — Int, `disabledRoles` — Set<ModelRole>
    /// - Output: TurnRouteGraph
    /// - What: Builds the minimum honest chain for a mode and attachment shape.
    /// - Dependencies: `AgentMode`, `ModelRole`, `TurnRouteGraph`
    package static func build(
        agentMode: AgentMode,
        hasImages: Bool = false,
        mainSupportsVision: Bool? = nil,
        maxReviewCycles: Int = 2,
        disabledRoles: Set<ModelRole> = []
    ) -> TurnRouteGraph {
        let needsVision = hasImages && mainSupportsVision == false
        var roles: [ModelRole] = []
        if needsVision { roles.append(.vision) }
        switch agentMode {
        case .plan:
            roles.append(contentsOf: [.planning, .finalResponse])
        case .compose:
            roles.append(contentsOf: [.dispatch, .execution, .finalResponse])
        case .build:
            roles.append(contentsOf: [.dispatch, .planning, .research, .execution, .review, .finalResponse])
        }
        let mandatory = mandatoryRoles(agentMode: agentMode)
        roles.removeAll { role in
            disabledRoles.contains(role) && !mandatory.contains(role) && role != .vision
        }
        return TurnRouteGraph(
            initialRoles: roles,
            maxReviewCycles: maxReviewCycles,
            requiresVisionFallback: needsVision
        )
    }

    /// Roles a mode cannot run without: the step that does the work.
    ///
    /// - Input: режим агента. - Output: роли, которые нельзя выключить.
    /// - What: Build/Compose — исполнитель, Plan — планировщик.
    /// - Dependencies: `AgentMode`.
    package static func mandatoryRoles(agentMode: AgentMode) -> Set<ModelRole> {
        agentMode == .plan ? [.planning] : [.execution]
    }

    /// Short human-readable preview of the chain, without executing it.
    package var chainPreview: String {
        initialRoles.map(\.displayName).joined(separator: " → ")
    }
}

/// Executes a route graph against an injected transport closure.
///
/// The runner has no network or UI dependency: every role request is delegated
/// to the caller, so tests prove ordering, limits, cancellation and honest
/// journaling independently from a particular provider transport.
package struct TurnRouteRunner: Sendable {
    package typealias Perform = @Sendable (ModelRole, ModelAssignment, String) async throws -> ModelRoleResult

    package let configuration: ModelRoutingConfiguration
    package let primary: ModelAssignment
    package let graph: TurnRouteGraph
    package let resolver: ModelRouteResolver

    /// Prepares a resolver from the same configuration and primary selection.
    package init(configuration: ModelRoutingConfiguration, primary: ModelAssignment, graph: TurnRouteGraph) {
        self.configuration = configuration
        self.primary = primary
        self.graph = graph
        self.resolver = ModelRouteResolver(configuration: configuration, primary: primary)
    }

    /// Runs all initial nodes, bounded review corrections and returns evidence.
    ///
    /// Вход: id сессии, исходный пользовательский запрос, closure фактической
    /// отправки каждой роли.
    /// Выход: `TurnRouteReport` или брошенная ошибка/отмена; скрытый fallback
    /// запрещён.
    /// Зависимости: `runCollecting`.
    /// - Input: `sessionID` — String?, `request` — String, `perform` — Perform
    /// - Output: TurnRouteReport
    /// - What: Runs all initial nodes, bounded review corrections and returns evidence.
    /// - Dependencies: `Perform`, `TurnRouteReport`
    package func run(sessionID: String?, request: String, perform: Perform) async throws -> TurnRouteReport {
        let outcome = await runCollecting(sessionID: sessionID, request: request, perform: perform)
        if let error = outcome.error { throw error }
        return outcome.report
    }

    /// Same execution as `run`, but the journal of every node that ran is
    /// returned even when the graph stopped on an error or cancellation —
    /// the routing panel must show the failed node with its real assignment
    /// instead of losing the evidence.
    ///
    /// Вход: те же, что у `run`.
    /// Выход: `TurnRouteRunOutcome` — журнал всегда, ошибка при провале.
    /// Зависимости: `ModelRouteResolver`, `ReviewResponseParser`.
    package func runCollecting(sessionID: String?, request: String, perform: Perform) async -> TurnRouteRunOutcome {
        var entries: [TurnRouteJournalEntry] = []
        var artifacts: [ModelRole: String] = [:]

        do {
            for role in graph.initialRoles {
                if role == .review {
                    let reviewOutcome = try await runReviewCycle(
                        sessionID: sessionID,
                        request: request,
                        artifacts: &artifacts,
                        entries: &entries,
                        perform: perform
                    )
                    if reviewOutcome == .reviewLimitReached {
                        return TurnRouteRunOutcome(
                            report: TurnRouteReport(entries: entries, finalText: nil, outcome: .reviewLimitReached),
                            error: nil
                        )
                    }
                    continue
                }

                let result = try await execute(
                    role,
                    sessionID: sessionID,
                    request: request,
                    artifacts: artifacts,
                    entries: &entries,
                    perform: perform
                )
                artifacts[role] = result.text
                if role == .finalResponse {
                    return TurnRouteRunOutcome(
                        report: TurnRouteReport(entries: entries, finalText: result.text, outcome: .completed),
                        error: nil
                    )
                }
            }

            return TurnRouteRunOutcome(
                report: TurnRouteReport(
                    entries: entries,
                    finalText: artifacts[.finalResponse] ?? artifacts[.correction]
                        ?? artifacts[.execution] ?? artifacts[.planning],
                    outcome: .completed
                ),
                error: nil
            )
        } catch {
            return TurnRouteRunOutcome(
                report: TurnRouteReport(entries: entries, finalText: nil, outcome: .failed),
                error: error
            )
        }
    }

    /// Runs one review; concrete findings trigger correction and re-review.
    ///
    /// Вход: общие артефакты графа, журнал, transport closure.
    /// Выход: `completed` или `reviewLimitReached`.
    /// Зависимости: `ReviewResponseParser`, `execute`.
    /// - Input: `sessionID` — String?, `request` — String, `artifacts` — inout [ModelRole: String], `entries` — inout [TurnRouteJournalEntry], `perform` — Perform
    /// - Output: TurnRouteOutcome
    /// - What: Runs one review; concrete findings trigger correction and re-review.
    /// - Dependencies: `ModelRole`, `TurnRouteJournalEntry`, `Perform`, `TurnRouteOutcome`, `ReviewResponseParser.issues`, `ReviewResponseParser.findingsText`
    private func runReviewCycle(
        sessionID: String?,
        request: String,
        artifacts: inout [ModelRole: String],
        entries: inout [TurnRouteJournalEntry],
        perform: Perform
    ) async throws -> TurnRouteOutcome {
        var cycles = 0
        while true {
            try Task.checkCancellation()
            cycles += 1
            let reviewResult = try await execute(
                .review,
                sessionID: sessionID,
                request: request,
                artifacts: artifacts,
                entries: &entries,
                perform: perform
            )
            artifacts[.review] = reviewResult.text
            let issues = ReviewResponseParser.issues(from: reviewResult.text)
            if issues.isEmpty { return .completed }
            guard cycles < graph.maxReviewCycles else { return .reviewLimitReached }

            var correctionArtifacts = artifacts
            correctionArtifacts[.review] = ReviewResponseParser.findingsText(issues)
            let correction = try await execute(
                .correction,
                sessionID: sessionID,
                request: request,
                artifacts: correctionArtifacts,
                entries: &entries,
                perform: perform
            )
            artifacts[.correction] = correction.text
            artifacts[.execution] = correction.text
        }
    }

    /// Executes and journals a single role without any alternative provider.
    ///
    /// Вход: роль, id сессии, исходный запрос, накопленные артефакты, журнал,
    /// transport closure.
    /// Выход: реальный результат роли.
    /// Зависимости: `ModelRouteResolver`, `TurnRoutePrompts`.
    /// - Input: `role` — ModelRole, `sessionID` — String?, `request` — String, `artifacts` — [ModelRole: String], `entries` — inout [TurnRouteJournalEntry], `perform` — Perform
    /// - Output: ModelRoleResult
    /// - What: Executes and journals a single role without any alternative provider.
    /// - Dependencies: `ModelRole`, `TurnRouteJournalEntry`, `Perform`, `ModelRoleResult`, `TurnRoutePrompts.input`
    private func execute(
        _ role: ModelRole,
        sessionID: String?,
        request: String,
        artifacts: [ModelRole: String],
        entries: inout [TurnRouteJournalEntry],
        perform: Perform
    ) async throws -> ModelRoleResult {
        try Task.checkCancellation()
        let assignment = try resolver.validatedAssignment(for: role)
        let input = TurnRoutePrompts.input(
            role: role,
            request: request,
            artifacts: artifacts
        )
        var entry = TurnRouteJournalEntry(
            id: UUID().uuidString,
            sessionID: sessionID,
            role: role,
            assignment: assignment,
            startedAt: Date(),
            finishedAt: nil,
            inputArtifacts: Array(artifacts.keys.map(\.rawValue)).sorted(),
            result: nil,
            usage: nil,
            rawResponses: nil,
            error: nil
        )
        do {
            let result = try await perform(role, assignment, input)
            entry.finishedAt = Date()
            entry.result = result.text
            entry.usage = result.usage
            entry.rawResponses = result.rawResponses
            entries.append(entry)
            try Task.checkCancellation()
            return result
        } catch {
            entry.finishedAt = Date()
            entry.error = error.localizedDescription
            entries.append(entry)
            throw error
        }
    }
}

/// Minimal JSON contract for an independent review result.
package enum ReviewResponseParser {
    private struct Payload: Decodable {
        package let issues: [String]?
        package let complete: Bool?
    }

    /// Extracts concrete issues; malformed output is never treated as clean.
    ///
    /// Вход: текст ответа ревью-модели.
    /// Выход: массив проблем; невалидный JSON даёт одну ошибку парсинга.
    /// Зависимости: `JSONDecoder`.
    /// - Input: `text` — String
    /// - Output: [String]
    /// - What: Extracts concrete issues; malformed output is never treated as clean.
    /// - Dependencies: `JSONDecoder`, `Payload.self`, `Review`, `JSON`
    package static func issues(from text: String) -> [String] {
        guard let data = firstJSONObject(in: text)?.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? ["Review response is empty"] : ["Review response is not valid JSON: \(trimmed.prefix(200))"]
        }
        if let issues = payload.issues { return issues.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
        return payload.complete == true ? [] : ["Review did not confirm completion"]
    }

    /// Stable findings block sent to the correction role.
    /// - Input: `issues` — [String]
    /// - Output: String
    /// - What: Stable findings block sent to the correction role.
    /// - Dependencies: нет
    package static func findingsText(_ issues: [String]) -> String {
        issues.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")
    }

    /// - Input: `text`.
    /// - Output: первый сбалансированный JSON-объект или nil.
    /// - What: ищет первую `{` и считает глубину скобок.
    /// - Dependencies: нет.
    private static func firstJSONObject(in text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        for (offset, character) in text[start...].enumerated() {
            if character == "{" { depth += 1 }
            if character == "}" {
                depth -= 1
                if depth == 0 {
                    let end = text.index(start, offsetBy: offset)
                    return String(text[start...end])
                }
            }
        }
        return nil
    }
}

/// Builds factual prompts for every role from the user request and artifacts.
package enum TurnRoutePrompts {
    /// Role-specific instruction plus prior results, with no invented evidence.
    ///
    /// Вход: роль, исходный запрос, артефакты предыдущих узлов.
    /// Выход: полный промпт роли.
    /// Зависимости: `ModelRole`.
    /// - Input: `role` — ModelRole, `request` — String, `artifacts` — [ModelRole: String]
    /// - Output: String
    /// - What: Role-specific instruction plus prior results, with no invented evidence.
    /// - Dependencies: `ModelRole`, `User`
    package static func input(role: ModelRole, request: String, artifacts: [ModelRole: String]) -> String {
        var sections: [String] = [role.roleDescription, "User request:\n\(request)"]
        for dependency in dependencies(for: role) {
            if let artifact = artifacts[dependency]?.trimmingCharacters(in: .whitespacesAndNewlines), !artifact.isEmpty {
                sections.append("\(dependency.displayName) result:\n\(artifact)")
            }
        }
        sections.append(roleRule(role))
        return sections.joined(separator: "\n\n")
    }

    /// Fixed dependency order used when constructing each prompt.
    /// - Input: `role` — ModelRole
    /// - Output: [ModelRole]
    /// - What: Fixed dependency order used when constructing each prompt.
    /// - Dependencies: `ModelRole`
    private static func dependencies(for role: ModelRole) -> [ModelRole] {
        switch role {
        case .dispatch, .vision: return []
        case .planning: return [.vision, .dispatch]
        case .research: return [.vision, .dispatch, .planning]
        case .execution: return [.vision, .planning, .research]
        case .review: return [.planning, .research, .execution]
        case .correction: return [.execution, .review]
        case .compaction, .toolCall: return []
        case .finalResponse: return [.vision, .planning, .research, .execution, .review, .correction]
        }
    }

    /// - Input: `role` — роль модели.
    /// - Output: текст инструкции для роли.
    /// - What: свой промпт на каждую роль (dispatch/planning/…).
    /// - Dependencies: `ModelRole`.
    private static func roleRule(_ role: ModelRole) -> String {
        switch role {
        case .dispatch:
            return #"Return only JSON: {"branches":["code"|"text"|"web"|"image"],"needsPlan":true|false}"#
        case .planning:
            return "Return a concrete implementation plan with acceptance criteria. Do not modify files."
        case .research:
            return "Summarize only supplied evidence and missing information. Do not invent file contents."
        case .execution:
            return "Implement the requested work using the plan and evidence. Report only actions actually completed."
        case .review:
            return #"Return only JSON: {"issues":["specific problem"],"complete":true|false}"#
        case .correction:
            return "Fix every concrete review finding or explain exactly why a finding cannot be fixed."
        case .compaction:
            return "Produce a factual compact summary suitable for the next model."
        case .vision:
            return "Describe visible text, UI elements and layout exactly as observed. Do not guess hidden content."
        case .finalResponse:
            return "Combine actual completed work into the final answer. Never claim unexecuted changes."
        case .toolCall:
            return "Return exactly one tool call for the action described above."
        }
    }
}

/// Durable routing evidence per chat, kept outside credentials and model output.
package struct ModelRouteJournalStore {
    private let defaults: UserDefaults
    private let key = "com.mycoder.modelRouteJournal"
    private let maxEntriesPerSession = 50

    package init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Appends one executed node to the selected chat's journal.
    /// - Input: `entry` — TurnRouteJournalEntry
    /// - Output: нет
    /// - What: Appends one executed node to the selected chat's journal.
    /// - Dependencies: `TurnRouteJournalEntry`
    package func append(_ entry: TurnRouteJournalEntry) {
        guard let sessionID = entry.sessionID, !sessionID.isEmpty else { return }
        var map = loadAll()
        var entries = map[sessionID] ?? []
        entries.append(entry)
        if entries.count > maxEntriesPerSession {
            entries.removeFirst(entries.count - maxEntriesPerSession)
        }
        map[sessionID] = entries
        save(map)
    }

    /// Returns the persisted graph evidence for one chat.
    /// - Input: `sessionID` — String?
    /// - Output: [TurnRouteJournalEntry]
    /// - What: Returns the persisted graph evidence for one chat.
    /// - Dependencies: `TurnRouteJournalEntry`
    package func entries(sessionID: String?) -> [TurnRouteJournalEntry] {
        guard let sessionID, !sessionID.isEmpty else { return [] }
        return loadAll()[sessionID] ?? []
    }

    /// Removes routing evidence when a chat is deleted.
    /// - Input: `sessionID` — String
    /// - Output: нет
    /// - What: Removes routing evidence when a chat is deleted.
    /// - Dependencies: нет
    package func clear(sessionID: String) {
        var map = loadAll()
        map.removeValue(forKey: sessionID)
        save(map)
    }

    /// - Input: нет.
    /// - Output: журнал маршрутов по сессиям.
    /// - What: декодирует из defaults, пусто при отсутствии/ошибке.
    /// - Dependencies: `defaults`, `key`, `JSONDecoder`.
    private func loadAll() -> [String: [TurnRouteJournalEntry]] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: [TurnRouteJournalEntry]].self, from: data)) ?? [:]
    }

    /// - Input: журнал по сессиям.
    /// - Output: нет.
    /// - What: кодирует и пишет в defaults.
    /// - Dependencies: `defaults`, `key`, `JSONEncoder`.
    private func save(_ map: [String: [TurnRouteJournalEntry]]) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: key)
    }
}




