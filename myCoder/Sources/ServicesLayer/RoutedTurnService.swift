import Foundation

import MyCoderCore
import MyCoderStorage
/// UI-facing status of one routed turn. `failed` always carries the honest
/// message naming the failed node; no status pretends success it did not earn.
package enum RoutedTurnStatus: Equatable, Sendable {
    case completed
    case reviewLimitReached
    case cancelled
    case failed(message: String)
}

/// Everything the routed executor needs, captured as Sendable values on the
/// main actor before the turn leaves for the background.
package struct RoutedTurnSnapshot: Sendable {
    package var configuration: ModelRoutingConfiguration
    package var primary: ModelAssignment
    package var context: RoleTransportContext
    /// providerID → modelIDs catalog snapshot used for pre-send validation.
    package var availableModels: [String: [String]]
    /// Catalog vision facts per assignment (nil value = "not reported").
    package var visionSupport: [ModelAssignment: Bool]
    /// Whether the composer's main model supports vision (nil = unknown).
    package var mainSupportsVision: Bool?
    package var agentMode: AgentMode
    package var sessionID: String?
    /// Fully composed request text (system + context + user message).
    package var request: String
    package var roleGuidance: RoutedRolePromptGuidance? = nil
    package var guidanceFence: RoutedGuidancePhysicalFence? = nil
    package var images: [ClipboardImage]

    package init(configuration: ModelRoutingConfiguration, primary: ModelAssignment, context: RoleTransportContext, availableModels: [String: [String]], visionSupport: [ModelAssignment: Bool], mainSupportsVision: Bool? = nil, agentMode: AgentMode, sessionID: String? = nil, request: String, images: [ClipboardImage],
                 roleGuidance: RoutedRolePromptGuidance? = nil,
                 guidanceFence: RoutedGuidancePhysicalFence? = nil) {
        self.configuration = configuration
        self.primary = primary
        self.context = context
        self.availableModels = availableModels
        self.visionSupport = visionSupport
        self.mainSupportsVision = mainSupportsVision
        self.agentMode = agentMode
        self.sessionID = sessionID
        self.request = request
        self.roleGuidance = roleGuidance
        self.guidanceFence = guidanceFence
        self.images = images
    }
}

/// Full evidence of one routed turn for the chat message and the panel.
package struct RoutedTurnOutcome: Sendable {
    package var status: RoutedTurnStatus
    package var finalText: String?
    package var entries: [TurnRouteJournalEntry]
    package var usage: UsageCapture?
    package var chips: [String]
    package var rawResponses: [String]?

    package init(status: RoutedTurnStatus, finalText: String? = nil, entries: [TurnRouteJournalEntry], usage: UsageCapture? = nil, chips: [String], rawResponses: [String]? = nil) {
        self.status = status
        self.finalText = finalText
        self.entries = entries
        self.usage = usage
        self.chips = chips
        self.rawResponses = rawResponses
    }
}

/// Pure presentation/aggregation logic of a routed turn. No UI, no network —
/// every function is testable from journal entries alone.
package enum RoutedTurnLogic {

    /// Sums provider-reported tokens of all journalled nodes into one capture.
    ///
    /// Вход: журнал узлов хода. Выход: `UsageCapture` с modelID «routed:N
    /// nodes» и providerID из всех провайдеров (sorted, «+»); nil, если ни
    /// один провайдер не сообщил токенов.
    /// Зависимости: `UsageCapture`, `TurnRouteJournalEntry`.
    /// - Input: `entries` — [TurnRouteJournalEntry]
    /// - Output: UsageCapture?
    /// - What: Sums provider-reported tokens of all journalled nodes into one capture.
    /// - Dependencies: `TurnRouteJournalEntry`, `UsageCapture`
    package static func aggregateUsage(entries: [TurnRouteJournalEntry]) -> UsageCapture? {
        let prompt = entries.reduce(0) { $0 + ($1.usage?.inputTokens ?? 0) }
        let completion = entries.reduce(0) { $0 + ($1.usage?.outputTokens ?? 0) }
        guard prompt > 0 || completion > 0 else { return nil }
        let providerID = Set(entries.map(\.assignment.providerID)).sorted().joined(separator: "+")
        return UsageCapture(
            promptTokens: prompt,
            completionTokens: completion,
            costUSD: nil,
            modelID: "routed:\(entries.count) nodes",
            providerID: providerID
        )
    }

    /// Per-node route chips: «Role → provider/model», ⚠️ for unfinished nodes.
    ///
    /// Вход: журнал узлов. Выход: строки для `MessagePartContent.routeInfo`.
    /// Зависимости: `TurnRouteJournalEntry.isCompleted`.
    /// Видимая форма чипа: UUID провайдера/чата — техническая подпись,
    /// на экране не нужна; полный чип с UUID остаётся данным для тултипа.
    ///
    /// - Input: `chip` — сырой чип «Роль → providerID/model» или «chat UUID».
    /// - Output: тот же чип без UUID-токена и висячих разделителей.
    /// - What: регулярка вырезает UUID, затем чинит «→ /» и двойные пробелы.
    /// - Dependencies: нет (чистая функция).
    package static func displayChip(_ chip: String) -> String {
        let pattern = "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return chip }
        let range = NSRange(chip.startIndex..<chip.endIndex, in: chip)
        var result = regex.stringByReplacingMatches(in: chip, range: range, withTemplate: "")
        result = result
            .replacingOccurrences(of: "→ /", with: "→ ")
            .replacingOccurrences(of: "//", with: "/")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? chip : result
    }

    /// - Input: `entries` — журнал маршрутизации хода.
    /// - Output: короткие подписи «роль → провайдер/модель» с ⚠️ для незавершённых.
    /// - What: готовит строки для UI-панели маршрутов.
    /// - Dependencies: `TurnRouteJournalEntry`.
    package static func chips(entries: [TurnRouteJournalEntry]) -> [String] {
        entries.map { entry in
            let prefix = entry.isCompleted ? "" : "⚠️ "
            return "\(prefix)\(entry.role.displayName) → \(entry.assignment.providerID)/\(entry.assignment.modelID)"
        }
    }

    /// Honest failure text: names the failed node, its real assignment and the
    /// fact that no alternative provider was silently used (M1 contract).
    ///
    /// Вход: журнал (ищем последний узел с ошибкой), ошибка графа.
    /// Выход: пользовательское сообщение.
    /// Зависимости: `TurnRouteJournalEntry`.
    /// - Input: `entries` — [TurnRouteJournalEntry], `error` — Error
    /// - Output: String
    /// - What: Honest failure text: names the failed node, its real assignment and the fact that no alternative provider was silently used (M1 contract).
    /// - Dependencies: `TurnRouteJournalEntry`, `No`, `Route`
    package static func failureMessage(entries: [TurnRouteJournalEntry], error: Error) -> String {
        guard let failed = entries.last(where: { $0.error != nil }) else {
            return "\(error.localizedDescription) No fallback provider was used."
        }
        let detail = failed.error ?? error.localizedDescription
        return "Route failed at \(failed.role.displayName) (\(failed.assignment.providerID)/\(failed.assignment.modelID)): \(detail) No fallback provider was used."
    }

    /// Visible degradation for the review limit: the concrete findings plus
    /// the last real draft, so the user never loses produced work.
    ///
    /// Вход: отчёт графа с outcome .reviewLimitReached.
    /// Выход: текст для сообщения чата.
    /// Зависимости: `ReviewResponseParser`.
    /// - Input: `report` — TurnRouteReport
    /// - Output: String
    /// - What: Visible degradation for the review limit: the concrete findings plus the last real draft, so the user never loses produced work.
    /// - Dependencies: `TurnRouteReport`, `Review`, `NOT`
    package static func reviewLimitText(report: TurnRouteReport) -> String {
        let findings = report.entries.last(where: { $0.role == .review })?.result ?? ""
        let draft = report.entries.last(where: { $0.role == .execution || $0.role == .correction })?.result ?? ""
        var text = "Review limit reached: the reviewer still reports findings, so the answer is NOT marked complete.\n\nFindings:\n\(findings)"
        if !draft.isEmpty {
            text += "\n\nLast draft:\n\(draft)"
        }
        return text
    }

    /// Reads attached files that are real images into transportable payloads.
    ///
    /// Вход: файлы вложения. Выход: `ClipboardImage` только для файлов, чей
    /// mime по каталогу — изображение и чьё содержимое действительно читается.
    /// Зависимости: `MessagePartsBuilder`, `ClipboardImage.init?(imageData:)`.
    /// - Input: `files` — [FileInfo]
    /// - Output: [ClipboardImage]
    /// - What: Reads attached files that are real images into transportable payloads.
    /// - Dependencies: `FileInfo`, `ClipboardImage`, `MessagePartsBuilder.mimeType`, `MessagePartsBuilder.isImageMimeType`, `FileManager.default`, `ClipboardImage.from`
    package static func imageAttachments(files: [FileInfo]) -> [ClipboardImage] {
        files.compactMap { file in
            guard let path = file.path, !path.isEmpty else { return nil }
            let mime = MessagePartsBuilder.mimeType(for: file)
            guard MessagePartsBuilder.isImageMimeType(mime),
                  let data = FileManager.default.contents(atPath: path),
                  let image = ClipboardImage.from(imageData: data, mimeType: mime) else { return nil }
            return image
        }
    }

    /// Pre-send validation of EVERY node the graph can execute, against the
    /// real catalog. Fails loudly before any request leaves the machine.
    ///
    /// Вход: граф, резолвер, каталог моделей, vision-факты каталога.
    /// Выход: throws `ModelRoutingError` при любой неполноте/недоступности;
    /// .correction валидируется всегда, когда в графе есть .review.
    /// Зависимости: `ModelRouteResolver.validatedAssignment`.
    /// - Input: `graph` — TurnRouteGraph, `resolver` — ModelRouteResolver, `availableModels` — [String: [String]], `visionSupport` — [ModelAssignment: Bool]
    /// - Output: нет
    /// - What: Pre-send validation of EVERY node the graph can execute, against the real catalog. Fails loudly before any request leaves the machine.
    /// - Dependencies: `TurnRouteGraph`, `ModelRouteResolver`, `ModelAssignment`, `ModelRoutingError.visionUnavailable`
    package static func validateAllRoles(
        graph: TurnRouteGraph,
        resolver: ModelRouteResolver,
        availableModels: [String: [String]],
        visionSupport: [ModelAssignment: Bool]
    ) throws {
        var roles = graph.initialRoles
        if roles.contains(.review), !roles.contains(.correction) {
            roles.append(.correction)
        }
        for role in roles {
            let assignment = try resolver.validatedAssignment(for: role, availableModels: availableModels)
            if role == .vision, visionSupport[assignment] == false {
                throw ModelRoutingError.visionUnavailable
            }
        }
    }

    /// Folds the runner outcome into the UI-facing result. The journal is
    /// preserved on every path: failure, cancellation and review limit.
    ///
    /// Вход: отчёт графа + ошибка (если граф не дошёл до конца).
    /// Выход: `RoutedTurnOutcome`.
    /// Зависимости: `aggregateUsage`, `chips`, `failureMessage`, `reviewLimitText`.
    /// - Input: `report` — TurnRouteReport, `error` — Error?
    /// - Output: RoutedTurnOutcome
    /// - What: Folds the runner outcome into the UI-facing result. The journal is preserved on every path: failure, cancellation and review limit.
    /// - Dependencies: `TurnRouteReport`, `RoutedTurnOutcome`, `RoutedTurnStatus`, `CancellationError`
    package static func outcome(report: TurnRouteReport, error: Error?) -> RoutedTurnOutcome {
        let status: RoutedTurnStatus
        let finalText: String?
        if let error {
            if error is CancellationError {
                status = .cancelled
                finalText = nil
            } else {
                status = .failed(message: failureMessage(entries: report.entries, error: error))
                finalText = nil
            }
        } else if report.outcome == .reviewLimitReached {
            status = .reviewLimitReached
            finalText = reviewLimitText(report: report)
        } else {
            status = .completed
            finalText = report.finalText
        }
        let raw = report.entries.flatMap { $0.rawResponses ?? [] }
        return RoutedTurnOutcome(
            status: status,
            finalText: finalText,
            entries: report.entries,
            usage: aggregateUsage(entries: report.entries),
            chips: chips(entries: report.entries),
            rawResponses: raw.isEmpty ? nil : raw
        )
    }
}

/// Executes one routed turn from a captured snapshot. Thin orchestration over
/// `TurnRouteGraph` + `RoleRequestExecutor`; all decision logic is pure and
/// lives in `RoutedTurnLogic` / `RoutedImagesPolicy`.
package enum RoutedTurnExecutor {

    /// Runs the whole graph for one send.
    ///
    /// Вход: снимок (конфигурация, каталог, запрос, вложения), progress-колбэк
    /// «узел стартует», опциональный Sendable HTTP-транспорт (ТОЛЬКО тесты; в проде nil
    /// → реальный URLSession-транспорт).
    /// Выход: `RoutedTurnOutcome` — статус, финальный текст, журнал всех
    /// выполненных узлов, суммарный usage, chips и сырые ответы.
    /// Зависимости: `TurnRouteGraph`, `TurnRouteRunner`, `ModelRouteResolver`,
    /// `RoutedImagesPolicy`, `RoleRequestExecutor`, `RoleTransportResolver`.
    /// - Input: `snapshot` — RoutedTurnSnapshot, `progress` — (@Sendable (ModelRole, ModelAssignment) -> Void)?, `transport` — (any DirectChatTransport & Sendable)?
    /// - Output: RoutedTurnOutcome
    /// - What: Runs the whole graph for one send.
    /// - Dependencies: `RoutedTurnSnapshot`, `ModelRole`, `ModelAssignment`, `DirectChatTransport`, `RoutedTurnOutcome`, `TurnRouteGraph.build`
    package static func run(
        snapshot: RoutedTurnSnapshot,
        progress: (@Sendable (ModelRole, ModelAssignment) -> Void)? = nil,
        transport: (any DirectChatTransport & Sendable)? = nil
    ) async -> RoutedTurnOutcome {
        let graph = TurnRouteGraph.build(
            agentMode: snapshot.agentMode,
            hasImages: !snapshot.images.isEmpty,
            mainSupportsVision: snapshot.mainSupportsVision,
            disabledRoles: snapshot.configuration.disabledRoles
        )
        let resolver = ModelRouteResolver(configuration: snapshot.configuration, primary: snapshot.primary)
        if snapshot.roleGuidance?.plan != nil, snapshot.guidanceFence?.routes.matches(snapshot) != true {
            return .init(status: .failed(message: DirectRouteInvalidated().localizedDescription), entries: [], chips: [])
        }

        // 1) Validate every node against the real catalog BEFORE any send.
        do {
            try RoutedTurnLogic.validateAllRoles(
                graph: graph,
                resolver: resolver,
                availableModels: snapshot.availableModels,
                visionSupport: snapshot.visionSupport
            )
        } catch {
            return RoutedTurnOutcome(
                status: .failed(message: error.localizedDescription),
                finalText: nil, entries: [], usage: nil, chips: [], rawResponses: nil
            )
        }

        // 2) Decide which nodes carry the original images (catalog facts only).
        let context = snapshot.context
        let carriers = RoutedImagesPolicy.imageCarryingRoles(
            roles: graph.initialRoles,
            primary: snapshot.primary,
            assignments: { resolver.assignment(for: $0) },
            visionSupport: { snapshot.visionSupport[$0] },
            transportKind: { RoleTransportResolver.kind(for: $0, context: context) }
        )

        // 3) Vision fallback is mandatory: if the graph needs a vision node
        //    but no carrier can physically take the images — fail honestly.
        if graph.requiresVisionFallback, !carriers.contains(.vision) {
            return RoutedTurnOutcome(
                status: .failed(message: ModelRoutingError.visionUnavailable.localizedDescription),
                finalText: nil, entries: [], usage: nil, chips: [], rawResponses: nil
            )
        }

        // 4) Execute the graph; the executor is created INSIDE the sendable
        //    closure because RoleRequestExecutor is not Sendable.
        let images = snapshot.images
        var scopedGuidance = snapshot.roleGuidance
        if let rules = scopedGuidance?.ownerRules, !rules.isEmpty {
            scopedGuidance?.ownerRules = TurnRulePrompt.scoped(rules, allowed: [])
        }
        let roleGuidance = scopedGuidance
        let runOutcome = await TurnRouteRunner(
            configuration: snapshot.configuration,
            primary: snapshot.primary,
            graph: graph,
            roleGuidance: roleGuidance
        ).runCollecting(sessionID: snapshot.sessionID, request: snapshot.request) { role, assignment, input in
            var executor = RoleRequestExecutor(context: context)
            if let transport { executor.directTransport = transport }
            progress?(role, assignment)
            let physical = try snapshot.guidanceFence?.admission(role: role, assignment: assignment, context: context)
            if let physical { try await physical.authorize() }
            let reply = try await executor.send(role: role, assignment: assignment, input: input,
                images: carriers.contains(role) ? images : [], capturedDirectTarget: physical?.target,
                authorizeDispatch: physical?.authorize, roleGuidance: roleGuidance)
            if let physical { try await physical.authorize() }
            return reply
        }
        return RoutedTurnLogic.outcome(report: runOutcome.report, error: runOutcome.error)
    }
}
