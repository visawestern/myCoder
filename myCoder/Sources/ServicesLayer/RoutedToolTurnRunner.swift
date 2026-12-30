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
                 capturedWriterAuthorization: CapturedRoutedWriterAuthorization? = nil) {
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
package protocol RoutedTurnPresenter {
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

    /// - Input: чат. - Output: рабочая папка инструментов.
    /// - What: корень проекта для читающих ролей.
    /// - Dependencies: нет.
    func toolWorkingDirectory(sessionID: String?) -> String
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
        let execute = RoleToolExecutorFactory.make(
            projectRoot: input.capturedWriterToolRoot ?? presenter.toolWorkingDirectory(sessionID: input.sendSessionID),
            sessionID: input.sendSessionID, console: console, services: toolServices)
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
                                             execute: execute, state: &state)
                if !ok { return finish(messageID: state.assistantID, entries: state.entries, text: state.failure) }
            case .writer:
                let ok = await runWriterRole(
                    role, assignment: assignment,
                    text: RoutedToolTurnLogic.executorText(modelText: input.modelText, artifacts: state.artifacts),
                    state: &state)
                if !ok {
                    return finish(messageID: state.assistantID, entries: state.entries, text: state.writerRefusal)
                }
            case .reviewCycle:
                await runReviewCycles(graph: graph, resolver: resolver, execute: execute, state: &state)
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
                       images: [ClipboardImage], execute: @escaping RoleToolLoop.Execute,
                       progressInMessage: Bool = true, state: inout RoutedToolTurnState) async -> Bool {
        presenter.showRouteProgress(role: role, assignment: assignment,
                                    messageID: progressInMessage ? state.assistantID : nil)
        let prompt = TurnRoutePrompts.input(role: role, request: input.request, artifacts: state.artifacts)
        let startedAt = Date()
        let inputs = Array(state.artifacts.keys)
        let context = snapshot.context
        do {
            let result = try await RoleToolLoop(role: role, allowedTools: tools).run(
                baseInput: prompt,
                send: { text in
                    try await RoleRequestExecutor(context: context)
                        .send(role: role, assignment: assignment, input: text, images: images)
                },
                execute: execute)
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
        if input.instruction.contract.capturedAdmission != nil,
           input.capturedWriterAuthorization?.routes.permits(role: role, writer: target) != true {
            answer = RoutedToolTurnInput.capturedRouteRefusal
        } else {
            answer = await presenter.runWriter(target: target, text: text, messageID: state.assistantID, input: input)
        }
        if input.instruction.contract.capturedAdmission != nil, RoutedToolTurnInput.isCapturedWriterRefusal(answer) {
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
                         execute: @escaping RoleToolLoop.Execute, state: inout RoutedToolTurnState) async {
        guard state.artifacts[.execution] != nil else { return }
        let reviewAssignment = resolver.assignment(for: .review) ?? snapshot.primary
        let correctionAssignment = resolver.assignment(for: .correction) ?? snapshot.primary
        var cycle = 0
        while !Task.isCancelled {
            let ok = await runReaderRole(.review, assignment: reviewAssignment,
                                         tools: RoleToolAccess.readTools(for: .review), images: [],
                                         execute: execute, progressInMessage: false, state: &state)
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
                modelText: input.modelText,
                executionReport: state.artifacts[.correction] ?? state.artifacts[.execution] ?? "",
                findings: findings)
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
