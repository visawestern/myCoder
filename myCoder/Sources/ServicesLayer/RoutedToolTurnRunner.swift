import Foundation

import MyCoderCore
import MyCoderStorage
import MyCoderServicesLogging

/// Shared facts of one router tool turn.
package struct RoutedToolTurnInput {
    package let assistantID: String
    package let sendSessionID: String?
    package let request: String
    package let modelText: String
    package let files: [FileInfo]
    package let images: [ClipboardImage]
    package let preparation: SendContextPreparation
    package let instruction: TurnDelivery.Instruction
    package let agentMode: AgentMode
    package let isProjectlessTurn: Bool
    package let ordinaryPredecessorScope: OrdinaryStoredHistoryScope?
    package let capturedWriterAuthorization: CapturedRoutedWriterAuthorization?
    package let capturedReaderRegistry: CapturedRoutedProjectRegistryWitness?
    package let capturedRoleRoutes: CapturedRoutedWriterRoutes?
    package let roleGuidance: RoutedRolePromptGuidance?
    package let guidanceOwner: RoutedGuidanceDispatchOwner?
    package let capturedBrowserTab: CapturedBrowserTabKey?

    var writerModelText: String { roleGuidance?.writerText(evidence: modelText) ?? modelText }

    package var readerScope: CapturedRoutedReaderScope? {
        .init(registry: capturedReaderRegistry, predecessor: ordinaryPredecessorScope,
              sessionID: sendSessionID, isProjectless: isProjectlessTurn)
    }
    package static let capturedOwnerRefusal = "Local model error: The captured routed tool owner is unavailable."
    package static let capturedRouteRefusal = "Local model error: The captured routed writer route changed."

    /// - Input: a local writer reply, not arbitrary provider output authority.
    /// - Output: true for the host's two exact captured preflight refusals.
    /// - What: route failure text belongs on the original writer bubble.
    /// - Dependencies: fixed local refusal strings.
    package static func isCapturedWriterRefusal(_ text: String) -> Bool {
        text.utf8.elementsEqual(capturedOwnerRefusal.utf8) || text.utf8.elementsEqual(capturedRouteRefusal.utf8)
    }

    /// - Input: exact instruction and saved predecessor already retained by the routed graph.
    /// - Output: confirmed original registered-project root for an activated direct writer, or nil.
    /// - What: never borrow a later visible directory, standalone root or unrelated saved chat.
    /// - Dependencies: captured contract, typed direct environment and exact saved scope.
    package var capturedWriterToolRoot: String? {
        guard instruction.contract.capturedAdmission != nil, !isProjectlessTurn,
              let scope = ordinaryPredecessorScope, let session = sendSessionID,
              let registry = capturedWriterAuthorization?.registry,
              registry.owner == scope.owner, registry.storage == scope.storage,
              let root = instruction.directProjectEnvironment?.workingDirectory,
              root.hasPrefix("/"), !root.utf8.contains(0),
              scope.owner.sessionID.utf8.elementsEqual(session.utf8),
              scope.owner.storedDirectory.utf8.elementsEqual(root.utf8),
              scope.owner.storedProjectID.utf8.elementsEqual(root.utf8) else { return nil }
        return root
    }

    /// - Input: факты хода: сообщение, чат, запрос, текст модели, файлы,
    ///   картинки, подготовка контекста, контракт, режим, флаг «без проекта».
    /// - Output: вход хода.
    /// - What: хранит то, что нужно ролям графа.
    /// - Dependencies: нет.
    package init(assistantID: String, sendSessionID: String? = nil, request: String, modelText: String,
                 files: [FileInfo], images: [ClipboardImage], preparation: SendContextPreparation,
                 instruction: TurnDelivery.Instruction, agentMode: AgentMode, isProjectlessTurn: Bool,
                 ordinaryPredecessorScope: OrdinaryStoredHistoryScope? = nil,
                 capturedWriterAuthorization: CapturedRoutedWriterAuthorization? = nil,
                 capturedReaderRegistry: CapturedRoutedProjectRegistryWitness? = nil,
                 capturedRoleRoutes: CapturedRoutedWriterRoutes? = nil,
                 roleGuidance: RoutedRolePromptGuidance? = nil,
                 guidanceOwner: RoutedGuidanceDispatchOwner? = nil,
                 capturedBrowserTab: CapturedBrowserTabKey? = nil) {
        self.assistantID = assistantID
        self.sendSessionID = sendSessionID
        self.request = request
        self.modelText = modelText
        self.files = files
        self.images = images
        self.preparation = preparation
        self.instruction = instruction
        self.agentMode = agentMode
        self.isProjectlessTurn = isProjectlessTurn
        self.ordinaryPredecessorScope = ordinaryPredecessorScope
        self.capturedWriterAuthorization = capturedWriterAuthorization
        self.capturedReaderRegistry = capturedReaderRegistry
        self.capturedRoleRoutes = capturedRoleRoutes
        self.roleGuidance = roleGuidance
        self.guidanceOwner = guidanceOwner
        self.capturedBrowserTab = capturedBrowserTab
    }
}

/// Mutable progress of one tool turn.
package struct RoutedToolTurnState {
    package var assistantID: String
    package var artifacts: [ModelRole: String] = [:]
    package var entries: [TurnRouteJournalEntry] = []
    package var failure: String?
    package var writerRefusal: String?

    /// - Input: id текущего ответа, артефакты ролей, журнал, ошибка.
    /// - Output: состояние хода.
    /// - What: хранит прогресс графа ролей.
    /// - Dependencies: нет.
    package init(assistantID: String, artifacts: [ModelRole: String] = [:],
                 entries: [TurnRouteJournalEntry] = [], failure: String? = nil) {
        self.assistantID = assistantID
        self.artifacts = artifacts
        self.entries = entries
        self.failure = failure
    }
}

/// Показ хода маршрута в чате (книга, п. 3.1): строки прогресса, заметки,
/// новые ответы исправления, итог; исполнитель-писатель идёт обычным ходом
/// чата. Решения графа и запросы ролей — в `RoutedToolTurnRunner`.
@MainActor
package protocol RoutedTurnPresenter: AnyObject, Sendable {
    /// - Input: роль, модель, id ответа (nil — не трогать текст ответа).
    /// - Output: нет.
    /// - What: строка «⚙️ роль → провайдер/модель…», пока роль думает.
    /// - Dependencies: нет.
    func showRouteProgress(role: ModelRole, assignment: ModelAssignment, messageID: String?)

    /// - Input: текст и чат. - Output: нет.
    /// - What: системная строка в ленте (не входит в историю модели).
    /// - Dependencies: нет.
    func appendRouteNotice(_ text: String, sessionID: String?)

    /// - Input: чат. - Output: id нового ответа ассистента.
    /// - What: новый пузырь для ответа исправления.
    /// - Dependencies: нет.
    func startCorrectionMessage(sessionID: String?) -> String

    /// - Input: id ответа. - Output: нет.
    /// - What: писатель без цикла инструментов: честная заметка в ответе.
    /// - Dependencies: нет.
    func markWriterTextOnly(messageID: String)

    /// - Input: модель писателя, текст для модели, id ответа и ход.
    /// - Output: текст ответа после хода.
    /// - What: обычный ход чата с инструментами в этом ответе.
    /// - Dependencies: нет.
    func runWriter(target: RoutedToolTurnLogic.WriterTarget, text: String, messageID: String,
                   input: RoutedToolTurnInput) async -> String

    /// - Input: ход, id последнего ответа, журнал, текст итога, был ли писатель.
    /// - Output: нет.
    /// - What: журнал, метки маршрута, итог и возврат чата в покой.
    /// - Dependencies: нет.
    func finish(_ input: RoutedToolTurnInput, messageID: String, entries: [TurnRouteJournalEntry],
                text: String?, writerAnswered: Bool)

    /// - Input: the actual original captured reader scope.
    /// - Output: true only while its current live turn and registry remain valid.
    /// - What: prevents stale automatic reads; never consult the visible chat.
    /// - Dependencies: exact owner and phase.
    func isCapturedReaderCurrent(_ scope: CapturedRoutedReaderScope) -> Bool

    /// - Input: original exact direct reader target.
    /// - Output: true only while its actual provider still owns the captured endpoint.
    /// - What: no visible-route substitution before physical POST or retained reader evidence use.
    /// - Dependencies: live provider catalog, exact captured target.
    func isCapturedReaderDirectRouteCurrent(_ target: RotationTarget) -> Bool

    /// - Input: original registered non-direct reader target.
    /// - Output: true only while that exact configured transport still belongs to the original app.
    /// - What: denial-only; no direct fallback or new permissions.
    /// - Dependencies: retained role source and existing connection owner.
    func isCapturedReaderNonDirectRouteCurrent(_ target: CapturedRoutedNonDirectReaderRoute) -> Bool
}

extension RoutedTurnPresenter {
    /// - Input: original non-direct reader target.
    /// - Output: refusal unless a presenter explicitly proves current ownership.
    /// - What: never grant new route authority by default.
    /// - Dependencies: exact owner implementation.
    package func isCapturedReaderNonDirectRouteCurrent(_ target: CapturedRoutedNonDirectReaderRoute) -> Bool { false }
}

/// Router turn WITH tools (owner 2026-12-13), вне вью (книга, п. 3.1):
/// readers (planning, research, review) read the project with read-only
/// tools; writers (execution, correction) run in the chat's normal tool
/// loop; review → correction cycles; honest journal of every node.
@MainActor
package struct RoutedToolTurnRunner {
    let input: RoutedToolTurnInput
    let snapshot: RoutedTurnSnapshot
    let presenter: any RoutedTurnPresenter
    let console: ChatConsole?
    let toolServices: ToolRuntimeServices

    /// - Input: ход, снимок маршрута, показ, журнал окружения и сервисы
    ///   инструментов приложения (без них — свой пустой набор).
    /// - Output: исполнитель хода.
    /// - What: связывает граф ролей с чатом.
    /// - Dependencies: нет.
    package init(input: RoutedToolTurnInput, snapshot: RoutedTurnSnapshot,
                 presenter: any RoutedTurnPresenter, console: ChatConsole? = nil,
                 toolServices: ToolRuntimeServices = ToolRuntimeServices()) {
        self.input = input
        self.snapshot = snapshot
        self.presenter = presenter
        self.console = console
        self.toolServices = toolServices
    }

    /// - Input: нет.
    /// - Output: нет (итог в сообщении ассистента; замечания ревью — строкой
    ///   и новым ответом исправления).
    /// - What: контекст собран один раз; план и факты читающих ролей
    ///   дописываются исполнителю; ошибка узла останавливает ход честно.
    /// - Dependencies: `TurnRouteGraph`, `RoutedTurnLogic`, `RoutedImagesPolicy`,
    ///   `RoleToolExecutorFactory`, `RoutedToolTurnLogic`.
    package func run() async {
        if input.instruction.contract.capturedAdmission != nil,
           input.capturedWriterAuthorization?.routes.matches(snapshot) != true {
            return finish(messageID: input.assistantID, entries: [], text: RoutedToolTurnInput.capturedRouteRefusal)
        }
        let admitted: (TurnRouteGraph, ModelRouteResolver, Set<ModelRole>)
        do { admitted = try graphAdmission() }
        catch { return finish(messageID: input.assistantID, entries: [], text: error.localizedDescription) }
        let (graph, resolver, carriers) = admitted
        if input.roleGuidance?.plan != nil, snapshot.guidanceFence?.routes.matches(snapshot) != true {
            return finish(messageID: input.assistantID, entries: [], text: RoutedToolTurnInput.capturedOwnerRefusal)
        }
        let hasWriter = graph.initialRoles.contains { RoleToolAccess.writes($0) }
        var state = RoutedToolTurnState(assistantID: input.assistantID)

        for role in graph.initialRoles {
            guard !Task.isCancelled else { break }
            let assignment = resolver.assignment(for: role) ?? snapshot.primary
            switch RoutedToolTurnLogic.stage(for: role, graphHasWriter: hasWriter) {
            case .skip:
                continue
            case .reader(let tools):
                let ok = await runReaderRole(role, assignment: assignment, tools: tools,
                                             images: carriers.contains(role) ? snapshot.images : [],
                                             state: &state)
                if !ok { return finish(messageID: state.assistantID, entries: state.entries, text: state.failure) }
            case .writer:
                let ok = await runWriterRole(
                    role, assignment: assignment,
                    text: RoutedToolTurnLogic.executorText(modelText: input.writerModelText, artifacts: state.artifacts,
                        guided: input.roleGuidance != nil),
                    state: &state)
                if !ok {
                    return finish(messageID: state.assistantID, entries: state.entries, text: state.writerRefusal)
                }
            case .reviewCycle:
                await runReviewCycles(graph: graph, resolver: resolver, state: &state)
                if let refusal = state.writerRefusal {
                    return finish(messageID: state.assistantID, entries: state.entries, text: refusal)
                }
                if let failure = state.failure {
                    // The executor's answer stays; the review error is a notice.
                    presenter.appendRouteNotice(failure, sessionID: input.sendSessionID)
                    return finish(messageID: state.assistantID, entries: state.entries, text: nil)
                }
            }
        }
        let readerAnswer = hasWriter ? nil : (state.artifacts[.finalResponse] ?? state.artifacts[.planning])
        finish(messageID: state.assistantID, entries: state.entries, text: readerAnswer, writerAnswered: hasWriter)
    }

    /// - Input: the already captured role graph snapshot.
    /// - Output: validated graph, role resolver and actual image carriers.
    /// - What: deny invalid role assignments or missing vision before physical role requests.
    /// - Dependencies: TurnRouteGraph, RoutedTurnLogic, RoutedImagesPolicy.
    private func graphAdmission() throws -> (TurnRouteGraph, ModelRouteResolver, Set<ModelRole>) {
        let graph = TurnRouteGraph.build(agentMode: snapshot.agentMode, hasImages: !snapshot.images.isEmpty,
            mainSupportsVision: snapshot.mainSupportsVision, disabledRoles: snapshot.configuration.disabledRoles)
        let resolver = ModelRouteResolver(configuration: snapshot.configuration, primary: snapshot.primary)
        try RoutedTurnLogic.validateAllRoles(graph: graph, resolver: resolver,
            availableModels: snapshot.availableModels, visionSupport: snapshot.visionSupport)
        let context = snapshot.context
        let carriers = RoutedImagesPolicy.imageCarryingRoles(roles: graph.initialRoles, primary: snapshot.primary,
            assignments: { resolver.assignment(for: $0) }, visionSupport: { snapshot.visionSupport[$0] },
            transportKind: { RoleTransportResolver.kind(for: $0, context: context) })
        guard !graph.requiresVisionFallback || carriers.contains(.vision) else { throw ModelRoutingError.visionUnavailable }
        return (graph, resolver, carriers)
    }

    /// One reading role: one request, or a read-only tool loop.
    ///
    /// - Input: роль, модель, разрешённые инструменты, картинки, исполнитель
    ///   чтений, показывать ли прогресс в ответе, состояние.
    /// - Output: true — роль ответила; false — ошибка (текст в `state.failure`).
    /// - What: запрещённый инструмент не выполняется (`RoleToolLoop`).
    /// - Dependencies: `RoleToolLoop`, `RoleRequestExecutor`, `TurnRoutePrompts`.
    func runReaderRole(_ role: ModelRole, assignment: ModelAssignment, tools: Set<String>,
                       images: [ClipboardImage], progressInMessage: Bool = true,
                       state: inout RoutedToolTurnState) async -> Bool {
        presenter.showRouteProgress(role: role, assignment: assignment,
                                    messageID: progressInMessage ? state.assistantID : nil)
        let startedAt = Date()
        let inputs = Array(state.artifacts.keys)
        let context = snapshot.context
        let scope = input.readerScope
        let roleTools = scope == nil ? [] : RoleToolAccess.capturedReaderTools(for: role, proposed: tools)
        var scopedGuidance = input.roleGuidance
        if let rules = scopedGuidance?.ownerRules, !rules.isEmpty {
            scopedGuidance?.ownerRules = TurnRulePrompt.scoped(rules, allowed: roleTools.sorted())
        }
        let roleGuidance = scopedGuidance
        let prompt = TurnRoutePrompts.input(role: role, request: input.request, artifacts: state.artifacts, guidance: roleGuidance)
        let boundary: ReaderDispatchBoundary
        do { boundary = try readerDispatchBoundary(role: role, assignment: assignment, scope: scope, context: context) }
        catch {
            state.entries.append(RoutedToolTurnLogic.journalEntry(role: role, assignment: assignment,
                sessionID: input.sendSessionID, startedAt: startedAt, inputs: inputs, result: nil, error: error.localizedDescription))
            state.failure = RoutedToolTurnInput.capturedRouteRefusal
            return false
        }
        let current = boundary.current
        let execute = RoleToolExecutorFactory.make(scope: scope, role: role, allowedTools: roleTools,
            current: current, console: console, services: toolServices)
        do {
            let actualKind = RoleTransportResolver.kind(for: assignment, context: context)
            if scope != nil, case .openAICompatible = actualKind, boundary.target == nil { throw DirectRouteInvalidated() }
            let authorization = boundary.authorization
            let result = try await RoleToolLoop(role: role, allowedTools: roleTools).run(
                baseInput: prompt,
                send: { text in
                    if boundary.required, !current() { throw CancellationError() }
                    let reply = try await RoleRequestExecutor(context: context)
                        .send(role: role, assignment: assignment, input: text, images: images,
                            capturedDirectTarget: boundary.target, authorizeDispatch: authorization,
                            capturedNonDirectTarget: boundary.nonDirect,
                            authorizeNonDirectDispatch: boundary.nonDirectAuthorization, roleGuidance: roleGuidance)
                    if boundary.required, !current() { throw CancellationError() }
                    return reply
                },
                execute: execute)
            if boundary.nonDirect != nil, !current() { throw CancellationError() }
            state.artifacts[role] = result.text
            state.entries.append(RoutedToolTurnLogic.journalEntry(
                role: role, assignment: assignment, sessionID: input.sendSessionID,
                startedAt: startedAt, inputs: inputs, result: result, error: nil))
            return true
        } catch {
            state.entries.append(RoutedToolTurnLogic.journalEntry(
                role: role, assignment: assignment, sessionID: input.sendSessionID,
                startedAt: startedAt, inputs: inputs, result: nil, error: error.localizedDescription))
            state.failure = error is CancellationError
                ? L.t(AppLocalizationKey.locGenerationStopped)
                : RoutedTurnLogic.failureMessage(entries: state.entries, error: error)
            return false
        }
    }

    /// One writing role in the chat tool loop (files, commands, approvals).
    ///
    /// - Input: роль, модель, текст для модели, состояние.
    /// - Output: true — роль отработала; false — ошибка модели или остановка
    ///   (сообщение уже показывает это само).
    /// - What: пишет в текущее сообщение ассистента `state.assistantID`.
    /// - Dependencies: `RoutedToolTurnLogic`, `RoutedTurnPresenter.runWriter`.
    func runWriterRole(_ role: ModelRole, assignment: ModelAssignment, text: String,
                       state: inout RoutedToolTurnState) async -> Bool {
        let kind = RoleTransportResolver.kind(for: assignment, context: snapshot.context)
        let startedAt = Date()
        guard let target = RoutedToolTurnLogic.writerTarget(for: kind, providerID: assignment.providerID) else {
            state.entries.append(RoutedToolTurnLogic.journalEntry(
                role: role, assignment: assignment, sessionID: input.sendSessionID,
                startedAt: startedAt, inputs: [], result: nil, error: RoutedToolTurnLogic.textOnlyNote))
            presenter.markWriterTextOnly(messageID: state.assistantID)
            return false
        }
        let answer: String
        if (input.instruction.contract.capturedAdmission != nil
            && input.capturedWriterAuthorization?.routes.permits(role: role, writer: target) != true)
            || (input.roleGuidance?.plan != nil
                && snapshot.guidanceFence?.routes.permits(role: role, writer: target) != true) {
            answer = RoutedToolTurnInput.capturedRouteRefusal
        } else {
            answer = await presenter.runWriter(target: target, text: text, messageID: state.assistantID, input: input)
        }
        if (input.instruction.contract.capturedAdmission != nil || input.roleGuidance?.plan != nil),
           RoutedToolTurnInput.isCapturedWriterRefusal(answer) {
            state.writerRefusal = answer
        }
        let failed = RoutedToolTurnLogic.writerFailed(messageText: answer) || Task.isCancelled
        state.artifacts[role] = answer
        state.entries.append(RoutedToolTurnLogic.journalEntry(
            role: role, assignment: assignment, sessionID: input.sendSessionID,
            startedAt: startedAt, inputs: Array(state.artifacts.keys),
            result: failed ? nil : ModelRoleResult(text: answer), error: failed ? answer : nil))
        return !failed
    }

    /// Review → correction cycles. Each correction is a new assistant answer
    /// under a visible notice with the reviewer's findings.
    ///
    /// - Input: граф, резолвер, исполнитель чтений, состояние.
    /// - Output: нет (ошибка ревью — в `state.failure`).
    /// - What: не больше `graph.maxReviewCycles` исправлений; остаток
    ///   замечаний показывается честно, без «всё готово».
    /// - Dependencies: `runReaderRole`, `runWriterRole`, `ReviewResponseParser`.
    func runReviewCycles(graph: TurnRouteGraph, resolver: ModelRouteResolver,
                         state: inout RoutedToolTurnState) async {
        guard state.artifacts[.execution] != nil else { return }
        let reviewAssignment = resolver.assignment(for: .review) ?? snapshot.primary
        let correctionAssignment = resolver.assignment(for: .correction) ?? snapshot.primary
        var cycle = 0
        while !Task.isCancelled {
            let ok = await runReaderRole(.review, assignment: reviewAssignment,
                                         tools: RoleToolAccess.readTools(for: .review), images: [],
                                         progressInMessage: false, state: &state)
            guard ok else { return }
            let findings = ReviewResponseParser.issues(from: state.artifacts[.review] ?? "")
            if findings.isEmpty { return }
            guard cycle < graph.maxReviewCycles else {
                presenter.appendRouteNotice(
                    L.t("Review still has findings after the correction limit:") + "\n"
                        + ReviewResponseParser.findingsText(findings),
                    sessionID: input.sendSessionID)
                return
            }
            cycle += 1
            presenter.appendRouteNotice(
                L.t("Review found problems, the correction model is fixing them:") + "\n"
                    + ReviewResponseParser.findingsText(findings),
                sessionID: input.sendSessionID)
            state.assistantID = presenter.startCorrectionMessage(sessionID: input.sendSessionID)
            let text = RoutedToolTurnLogic.correctionText(
                modelText: input.writerModelText,
                executionReport: state.artifacts[.correction] ?? state.artifacts[.execution] ?? "",
                findings: findings, guided: input.roleGuidance != nil)
            guard await runWriterRole(.correction, assignment: correctionAssignment, text: text, state: &state) else {
                return
            }
        }
    }

    /// - Input: id последнего ответа, журнал, текст итога, был ли писатель.
    /// - Output: нет.
    /// - What: журнал пишется всегда, в том числе при ошибке и остановке.
    /// - Dependencies: `RoutedTurnPresenter.finish`.
    private func finish(messageID: String, entries: [TurnRouteJournalEntry], text: String?,
                        writerAnswered: Bool = false) {
        presenter.finish(input, messageID: messageID, entries: entries, text: text, writerAnswered: writerAnswered)
    }
}
