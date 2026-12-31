import Foundation

import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Router turn WITH tools (owner 2026-12-13): the context is assembled once by
/// the send pipeline (system prompt, point context, history) and handed down
/// the chain. Граф ролей и запросы ролей — в `RoutedToolTurnRunner`
/// (книга, п. 3.1); вью показывает прогресс, заметки и итог.
extension ChatPanelView {

    /// - Input: original selected routing configuration and agent mode.
    /// - Output: exact configured role assignments, or nil for the existing non-role route.
    /// - What: freeze the tool-enabled role configuration before the context compiler can suspend.
    /// - Dependencies: original route and existing provider catalog.
    @MainActor func capturePerRoleRoutes(_ configuration: ModelRoutingConfiguration,
                                         agentMode: AgentMode) -> CapturedRoutedWriterRoutes? {
        guard configuration.mode == .perRole,
              configuration.rolesUseTools || RoutedComposerGuidanceSlot.current != nil else { return nil }
        return .init(configuration: configuration, primary: appState.primaryModelAssignment(),
            context: appState.roleTransportContext(agentMode: agentMode),
            serveConnection: capturedLocalRoleServeConnection())
    }

    /// - Input: the original existing app-local Serve client.
    /// - Output: exact local connection witness or absence, never remote fallback.
    /// - What: preserve the role transport's existing loopback contract and synchronous disconnect authority.
    /// - Dependencies: app connection epoch, client identity and owning readiness.
    @MainActor private func capturedLocalRoleServeConnection() -> CapturedRoutedServeConnection? {
        let state = appState
        let port = state.serverPort
        guard state.serverConnected, AppState.serverConnectionEnabled(defaults: state.defaults),
              state.serverHost.utf8.elementsEqual("127.0.0.1".utf8),
              state.mimoClient.host.utf8.elementsEqual("127.0.0.1".utf8),
              state.mimoClient.port == port else { return nil }
        let epoch = state.server.routedRoleConnectionEpoch
        let client = ObjectIdentifier(state.mimoClient)
        return .init(port: port, current: { [weak state] in
            guard let state else { return false }
            return state.server.routedRoleConnectionEpoch == epoch
                && ObjectIdentifier(state.mimoClient) == client && state.serverConnected
                && state.serverPort == port && AppState.serverConnectionEnabled(defaults: state.defaults)
                && state.serverHost.utf8.elementsEqual("127.0.0.1".utf8)
        })
    }

    /// - Input: original per-role selection, saved predecessor and both captured physical roots.
    /// - Output: exact registered project receipt, or nil when any original owner/root cannot be proven.
    /// - What: never authorize an automatic reader from a mutable visible workspace or HOME.
    /// - Dependencies: typed saved registry, before the tool discovery callback.
    @MainActor func captureRoutedReaderRegistry(routes: CapturedRoutedWriterRoutes?, predecessor: OrdinaryStoredHistoryScope?,
                                               projectRoot: String, toolRoot: String) -> CapturedRoutedProjectRegistryWitness? {
        guard routes != nil, let predecessor, projectRoot.utf8.elementsEqual(predecessor.owner.storedDirectory.utf8),
              toolRoot.utf8.elementsEqual(projectRoot.utf8) else { return nil }
        return try? appState.databaseBridge.db.captureRoutedProjectRegistry(predecessor) // best-effort: missing registry denies automatic reads
    }

    /// - Input: original captured send, already assembled request and exact turn.
    /// - Output: routed graph invocation using that same saved registry and role snapshot.
    /// - What: keep reader and writer scope together without a mutable visible-project fallback.
    /// - Dependencies: RoutedToolTurnInput and existing per-role runner.
    package func runPreparedPerRoleTurn(_ prepared: DirectSendPreparationResult, instruction: TurnDelivery.Instruction,
        preparation: SendContextPreparation, request: String, files: [FileInfo], images: [ClipboardImage],
        turn: TurnPhaseCenter.Turn, roleGuidance: RoutedRolePromptGuidance? = nil,
        guidanceOwner: RoutedGuidanceDispatchOwner? = nil) async {
        await runPerRoleTurn(RoutedToolTurnInput(assistantID: prepared.assistantID, sendSessionID: prepared.sendSessionID,
            request: request, modelText: preparation.modelText, files: files, images: images,
            preparation: preparation, instruction: instruction, agentMode: prepared.agentMode,
            isProjectlessTurn: prepared.capturedProjectRoot.isEmpty, ordinaryPredecessorScope: prepared.ordinaryPredecessorScope,
            capturedWriterAuthorization: prepared.capturedRoutedWriterAuthorization,
            capturedReaderRegistry: prepared.capturedRoutedReaderRegistry, capturedRoleRoutes: prepared.capturedRoutedRoleRoutes,
            roleGuidance: roleGuidance, guidanceOwner: guidanceOwner,
            capturedBrowserTab: prepared.capturedBrowserTab),
            turn: turn)
    }

    /// Runs one per-role send. Chooses the tool turn or the old text-only
    /// chain (with a visible note when the executor cannot use tools).
    ///
    /// Вход: собранный ход (`RoutedToolTurnInput`).
    /// Выход: нет (сообщения, журнал маршрута и состояние чата обновлены).
    /// Что: один раз решает путь, затем роли идут по графу.
    /// Зависимости: `RoutedToolTurnLogic`, `runRoutedTurn`, `buildRoutedTurnSnapshot`,
    /// `RoutedToolTurnRunner`.
    package func runPerRoleTurn(_ input: RoutedToolTurnInput, turn: TurnPhaseCenter.Turn) async {
        if let sid = input.sendSessionID ?? messageStore.currentSessionID {
            appState.environment.console.store.log(
                sessionID: sid, "routed turn start (per-role tools)")
        }
        let presenter = await MainActor.run { ChatRoutedTurnPresenter(view: self, turn: turn) }
        let snapshot = await MainActor.run {
            buildRoutedTurnSnapshot(
                sessionID: input.sendSessionID,
                request: input.request,
                agentMode: input.agentMode,
                files: input.files,
                images: input.images,
                capturedWriterRoutes: input.capturedRoleRoutes ?? input.capturedWriterAuthorization?.routes,
                roleGuidance: input.roleGuidance, guidanceFence: presenter.guidanceFence(input)
            )
        }
        guard isSettledOrdinaryPredecessorCurrent(input.ordinaryPredecessorScope, sessionID: input.sendSessionID) else {
            failUnsettledOrdinaryDispatch(turn)
            return
        }
        let resolver = ModelRouteResolver(configuration: snapshot.configuration, primary: snapshot.primary)
        let executionKind = resolver.assignment(for: .execution)
            .map { RoleTransportResolver.kind(for: $0, context: snapshot.context) } ?? .unresolved
        let reason = RoutedToolTurnLogic.textOnlyReason(agentMode: input.agentMode, executionKind: executionKind)
        if let refusal = capturedRoutedPreflightRefusal(input, snapshot: snapshot, resolver: resolver,
                                                        executionKind: executionKind) {
            await MainActor.run {
                presenter.finish(input, messageID: input.assistantID,
                    entries: [], text: refusal, writerAnswered: false)
            }
            return
        }
        guard RoutedToolTurnLogic.toolsEnabled(snapshot.configuration), reason == nil else {
            await runRoutedTurn(assistantID: input.assistantID, turn: turn, snapshot: snapshot)
            if let reason, RoutedToolTurnLogic.toolsEnabled(snapshot.configuration) {
                await MainActor.run {
                    messageStore.append(TurnNoticeBuilder.warningNotice(L.t(reason)), to: input.sendSessionID)
                }
            }
            return
        }
        await RoutedToolTurnRunner(input: input, snapshot: snapshot,
                                   presenter: presenter,
                                   console: appState.environment.console,
                                   toolServices: appState.environment.toolServices).run()
    }

    /// - Input: original captured routed instruction and actual selected graph transport.
    /// - Output: exact local refusal or nil for an admitted/legacy route.
    /// - What: do not downgrade a captured writer into mutable text-only fallback.
    /// - Dependencies: registered project witness, frozen writer route and existing graph resolver.
    @MainActor private func capturedRoutedPreflightRefusal(_ input: RoutedToolTurnInput,
        snapshot: RoutedTurnSnapshot, resolver: ModelRouteResolver, executionKind: RoleTransportKind) -> String? {
        guard input.instruction.contract.capturedAdmission != nil else { return nil }
        guard input.capturedWriterToolRoot != nil, let registry = input.capturedWriterAuthorization?.registry,
              (try? appState.databaseBridge.db.isRoutedProjectRegistryCurrent(registry)) == true // best-effort: stale registry stops before any captured routed node
        else { return RoutedToolTurnInput.capturedOwnerRefusal }
        let writer = resolver.assignment(for: .execution).flatMap {
            RoutedToolTurnLogic.writerTarget(for: executionKind, providerID: $0.providerID)
        }
        guard RoutedToolTurnLogic.toolsEnabled(snapshot.configuration), let writer,
              input.capturedWriterAuthorization?.routes.permits(role: .execution, writer: writer) == true
        else { return RoutedToolTurnInput.capturedRouteRefusal }
        return nil
    }
}

/// Показ хода маршрута в чате (книга, п. 3.1).
@MainActor
package final class ChatRoutedTurnPresenter: RoutedTurnPresenter {
    let view: ChatPanelView
    private var turn: TurnPhaseCenter.Turn
    private let physicalWriterSession: URLSession?
    private let physicalRepairPost: CapturedToolCallRoleScope.Post?

    init(view: ChatPanelView, turn: TurnPhaseCenter.Turn, physicalWriterSession: URLSession? = nil,
         physicalRepairPost: CapturedToolCallRoleScope.Post? = nil) {
        self.view = view
        self.turn = turn
        self.physicalWriterSession = physicalWriterSession
        self.physicalRepairPost = physicalRepairPost
    }

    /// - Input: роль, модель, id ответа (nil — не трогать текст ответа).
    /// - Output: нет.
    /// - What: строка «⚙️ роль → провайдер/модель…» в пузыре, пока роль
    ///   думает; ревью не затирает уже готовый ответ исполнителя.
    /// - Dependencies: `TurnPhaseCenter`, `MessageStore.updateLiveAssistantReply`, `GenerationLogStore`.
    package func showRouteProgress(role: ModelRole, assignment: ModelAssignment, messageID: String?) {
        let progressTurn = turn
        let phases = view.appState.environment.turnPhases
        guard messageID == nil || messageID == progressTurn.assistantID,
              phases.move(to: .requesting, for: progressTurn) else { return }
        let model = "\(assignment.providerID)/\(assignment.modelID)"
        if let sessionID = progressTurn.sessionID {
            view.appState.environment.console.store.log(
                sessionID: sessionID, "role \(role.displayName) → \(model)")
        }
        let line = "⚙️ \(role.displayName) → \(model)…"
        if messageID != nil {
            let applied = view.messageStore.updateLiveAssistantReply(for: progressTurn, phases: phases) {
                $0.content = line
            }
            guard applied else { return }
        }
        // Review does not replace the answer. Only the same panel attempt
        // can change the label/busy status after synchronous observation.
        guard view.currentAssistantTurn == progressTurn, phases.isActive(progressTurn) else { return }
        if messageID != nil { view.streamingText = line }
        view.appState.isLoading = true
    }

    /// - Input: текст, id чата. - Output: нет.
    /// - What: системная строка в ленте (не входит в историю модели).
    /// - Dependencies: `TurnNoticeBuilder`, `messageStore`.
    package func appendRouteNotice(_ text: String, sessionID: String?) {
        view.messageStore.append(TurnNoticeBuilder.warningNotice(text), to: sessionID)
    }

    /// - Input: id чата. - Output: id нового сообщения ассистента.
    /// - What: новый пузырь для ответа исправления, ход снова «идёт».
    /// - Dependencies: `messageStore`, `appState`, `currentAssistantMessageID`.
    package func startCorrectionMessage(sessionID: String?) -> String {
        guard view.appState.environment.turnPhases.isActive(turn), !Task.isCancelled else {
            return turn.assistantID ?? ""
        }
        let id = UUID().uuidString
        turn = view.appState.beginGeneration(sessionID: sessionID, assistantID: id, continuing: turn)
        view.currentAssistantTurn = turn
        view.messageStore.append(Message(id: id, role: .assistant, content: "", isStreaming: true), to: sessionID)
        view.currentAssistantMessageID = id
        view.appState.isLoading = true
        view.streamingText = ""
        return id
    }

    /// - Input: id ответа. - Output: нет.
    /// - What: писатель без цикла инструментов — честная заметка в ответе.
    /// - Dependencies: `RoutedToolTurnLogic.textOnlyNote`, `MessageStore.updateLiveAssistantReply`.
    package func markWriterTextOnly(messageID: String) {
        let writerTurn = turn
        guard messageID == writerTurn.assistantID else { return }
        _ = view.messageStore.updateLiveAssistantReply(for: writerTurn, phases: view.appState.environment.turnPhases) {
            $0.content = L.t(RoutedToolTurnLogic.textOnlyNote)
            $0.isFinished = true
            $0.setStreaming(false)
        }
    }

    /// - Input: модель писателя, текст, id ответа и ход.
    /// - Output: текст ответа после хода.
    /// - What: обычный ход чата с инструментами в этом ответе.
    /// - Dependencies: `runOpenAICompatibleDirectTurn`.
    package func runWriter(target: RoutedToolTurnLogic.WriterTarget, text: String, messageID: String,
                           input: RoutedToolTurnInput) async -> String {
        let capturedRoot = input.capturedWriterToolRoot
        let authorization = input.instruction.contract.capturedAdmission == nil ? nil : input.capturedWriterAuthorization
        let registry = authorization?.registry
        let targets = authorization?.routes.directTargets(for: target)
            ?? (input.guidanceOwner == nil ? nil : input.capturedRoleRoutes?.directTargets(for: target))
        let guidanceFence = writerGuidanceFence(input, targets: targets)
        if input.roleGuidance?.plan != nil, guidanceFence == nil { return RoutedToolTurnInput.capturedOwnerRefusal }
        if let guidanceFence, !guidanceFence.ownerCurrent() { return RoutedToolTurnInput.capturedOwnerRefusal }
        if input.instruction.contract.capturedAdmission != nil {
            // No mutable root/registry or provider fallback on the first writer
            // or a correction. The runner carries the exact refusal to terminal delivery.
            guard messageID == turn.assistantID, input.sendSessionID == turn.sessionID,
                  capturedRoot != nil, let registry,
                  (try? view.appState.databaseBridge.db.isRoutedProjectRegistryCurrent(registry)) == true, // best-effort: unavailable registry refuses before transport
                  view.isSettledOrdinaryPredecessorCurrent(input.ordinaryPredecessorScope, sessionID: input.sendSessionID)
            else { return RoutedToolTurnInput.capturedOwnerRefusal }
            guard targets != nil else { return RoutedToolTurnInput.capturedRouteRefusal }
        }
        let subagent = guidanceFence.flatMap { writerSubagentLauncher(input, fence: $0) }
        let repairer = guidanceFence.flatMap { writerRepairer(input, fence: $0, model: target.model) }
        await view.runOpenAICompatibleDirectTurn(
            primary: RotationTarget(providerID: target.providerID, baseURL: target.baseURL,
                                    apiKey: target.apiKey, model: target.model),
            assistantID: messageID, sendSessionID: input.sendSessionID, turn: turn, finishesTurn: false,
            modelText: text, files: input.files, images: input.images,
            preparation: input.preparation, instruction: input.instruction,
            agentMode: input.agentMode, isProjectlessTurn: input.isProjectlessTurn,
            historyAdmission: .routed, ordinaryPredecessorScope: input.ordinaryPredecessorScope,
            capturedToolRoot: capturedRoot, capturedBrowserTab: input.capturedBrowserTab,
            capturedRoutedRegistry: registry, capturedRoutedTargets: targets,
            routedWriterFence: guidanceFence, routedWriterSession: physicalWriterSession,
            routedWriterSubagentLauncher: subagent, routedWriterRepairer: repairer)
        if let guidanceFence, !Task.isCancelled {
            if let refusal = guidanceFence.refusal { return refusal }
            if !guidanceFence.ownerCurrent() { return RoutedToolTurnInput.capturedOwnerRefusal }
        }
        let answer = view.messageStore.messages(in: input.sendSessionID).first {
            $0.role == .assistant && $0.id.utf8.elementsEqual(messageID.utf8)
        }?.content
        return answer ?? (authorization == nil ? "" : RoutedToolTurnInput.capturedOwnerRefusal)
    }

    /// Closes the turn: journal, route chips, final text where no writer
    /// answered, chat state back to idle.
    ///
    /// - Input: ход, id последнего ответа, журнал, текст итога (nil —
    ///   оставить ответ исполнителя), был ли исполнитель.
    /// - Output: нет.
    /// - What: журнал пишется всегда, в том числе при ошибке и остановке.
    /// - Dependencies: `AppState.recordRouteJournalEntry`, `MessageStore.deliverRoutedToolReply`.
    package func finish(_ input: RoutedToolTurnInput, messageID: String, entries: [TurnRouteJournalEntry],
                        text: String?, writerAnswered: Bool) {
        let settledTurn = turn
        // A different physical human/owner is not a place to write a stale
        // provider answer (or even a generic failure). Retire only the old phase.
        if let owner = input.guidanceOwner, !owner.current() {
            _ = view.messageStore.retireStaleRoutedAssistantPresentation(
                for: settledTurn, phases: view.appState.environment.turnPhases)
            _ = view.appState.endGeneration(settledTurn, phase: Task.isCancelled
                ? .cancelled : .failed(reason: RoutedToolTurnInput.capturedOwnerRefusal))
            view.clearOpenAIDirectPresentation(for: settledTurn)
            return
        }
        if let sid = settledTurn.sessionID {
            view.appState.environment.console.store.log(
                sessionID: sid, "routed tool turn finish entries=\(entries.count) text=\(text?.count ?? 0) chars")
        }
        for entry in entries { view.appState.recordRouteJournalEntry(entry) }
        let terminal: TurnPhase
        if Task.isCancelled {
            terminal = .cancelled
        } else if let error = entries.last?.error {
            terminal = .failed(reason: error)
        } else if let text, RoutedToolTurnInput.isCapturedWriterRefusal(text) {
            terminal = .failed(reason: text)
        } else {
            terminal = .finished
        }
        // The journal can outlive the attempt, but the reply and panel cannot.
        let phases = view.appState.environment.turnPhases
        guard settledTurn.assistantID == messageID else { return }
        view.messageStore.deliverRoutedToolReply(
            for: settledTurn, messageID: messageID, phases: phases, entries: entries,
            text: text, writerAnswered: writerAnswered,
            finish: { view.appState.endGeneration($0, phase: terminal) })
        guard view.currentAssistantTurn == settledTurn,
              phases.turn(for: settledTurn.sessionID) == settledTurn, !phases.isActive(settledTurn) else { return }
        if case .finished = terminal, writerAnswered { view.recordCompletion(settledTurn) }
        view.streamingText = ""
        view.currentAssistantMessageID = nil
        view.currentAssistantTurn = nil
        view.appState.isLoading = false
    }

    /// - Input: the original captured registered-project reader scope.
    /// - Output: true only while the exact routed phase and saved registry are alive.
    /// - What: no unrelated selected chat or HOME fallback can supply automatic reader authority.
    /// - Dependencies: TurnPhaseCenter, exact registered-project receipt, predecessor admission.
    package func isCapturedReaderCurrent(_ scope: CapturedRoutedReaderScope) -> Bool {
        let phases = view.appState.environment.turnPhases
        return !Task.isCancelled && phases.isActive(turn) && !phases.isOrdinaryTerminalReserved(turn)
            && turn.sessionID?.utf8.elementsEqual(scope.registry.owner.sessionID.utf8) == true
            && ((try? view.appState.databaseBridge.db.isRoutedProjectRegistryCurrent(scope.registry)) == true) // best-effort: stale registry denies read
            && view.isSettledOrdinaryPredecessorCurrent(scope.predecessor, sessionID: turn.sessionID)
    }

    /// - Input: actual receipt and this presenter's retained current attempt (including correction attempts).
    /// - Output: exact active owned human/phase or refusal.
    /// - What: no current visible scene is consulted after the original composer admission.
    /// - Dependencies: retained phase center and immutable physical human callback.
    private func guidanceOwnerCurrent(_ owner: RoutedGuidanceDispatchOwner) -> Bool {
        let phases = view.appState.environment.turnPhases
        return !Task.isCancelled && phases.isActive(turn) && !phases.isOrdinaryTerminalReserved(turn)
            && turn.sessionID?.utf8.elementsEqual(owner.sessionID.utf8) == true && owner.current()
    }

    /// - Input: exact initial guided role routes and actual saved human witness.
    /// - Output: physical role fence shared across readers and text-only nodes.
    /// - What: compare live direct provider identity as well as the retained owner on each POST.
    /// - Dependencies: original configuration, actual presenter phase and live route resolver.
    func guidanceFence(_ input: RoutedToolTurnInput) -> RoutedGuidancePhysicalFence? {
        guard let owner = input.guidanceOwner, let routes = input.capturedRoleRoutes else { return nil }
        let mode = input.agentMode
        return .init(routes: routes, current: { target in
            self.guidanceOwnerCurrent(owner) && self.guidedDirectRouteCurrent(target, agentMode: mode)
        })
    }

    /// - Input: exact writer route and originally captured rotation candidates.
    /// - Output: physical authorization for the same active writer/correction and saved human.
    /// - What: do not use a later visible rotation or mutable account.
    /// - Dependencies: captured route bytes, current presenter and existing direct authorization hook.
    private func writerGuidanceFence(_ input: RoutedToolTurnInput, targets: [RotationTarget]?)
        -> RoutedWriterDispatchFence? {
        guard let owner = input.guidanceOwner, let targets, !targets.isEmpty else { return nil }
        let mode = input.agentMode
        let writerTurn = turn
        return .init(targets: targets, owner: {
            self.turn == writerTurn && self.guidanceOwnerCurrent(owner)
        }, currentRoute: { target in
            self.guidedDirectRouteCurrent(target, agentMode: mode)
        })
    }

    /// - Input: retained actual writer, same-discovery tool contract and original saved human.
    /// - Output: an isolated explicit repair role, or nil when its original authority cannot be proved.
    /// - What: use the originally saved parent configuration, not a current visible chat or internal model.
    /// - Dependencies: exact captured registry, human observation and physical writer fence.
    private func writerRepairer(_ input: RoutedToolTurnInput, fence: RoutedWriterDispatchFence,
                                model: String) -> CapturedRoutedToolRepairer? {
        guard let owner = input.guidanceOwner, let human = owner.originalHuman,
              let guidance = input.roleGuidance, let registry = input.capturedWriterAuthorization?.registry,
              let route = input.capturedRoleRoutes?.toolCallRepairRoute, human.owner == registry.owner,
              human.storage == registry.storage, human.record.role == "user",
              human.record.content.utf8.elementsEqual(guidance.originalHumanPrompt.utf8),
              owner.sessionID.utf8.elementsEqual(registry.owner.sessionID.utf8) else { return nil }
        let state = view.appState, bridge = state.databaseBridge, mode = input.agentMode
        let repairFence = CapturedRoutedToolRepairFence(route: route, observe: {
            guard fence.currentAfterDispatch(), state.databaseBridge === bridge,
                  (try? bridge.db.isRoutedProjectRegistryCurrent(registry)) == true, // best-effort: deny a changed registered owner
                  let configuration = state.modelRoutingStore.configuration(
                    projectRoot: registry.owner.storedDirectory, sessionID: registry.owner.sessionID)
            else { return nil }
            return (configuration, state.roleTransportContext(agentMode: mode))
        })
        let post: CapturedToolCallRoleScope.Post
        if physicalWriterSession != nil {
            guard TestRunDetector.isRunningTests, let injected = physicalRepairPost else { return nil }
            post = injected
        } else {
            guard physicalRepairPost == nil else { return nil }
            post = { try await CapturedRoutedRepairHTTP.post($0) }
        }
        let sessionID = registry.owner.sessionID, console = state.environment.console
        let context = ToolCallRepairContext(sessionID: sessionID, model: model, turnID: turn.assistantID ?? input.assistantID,
            language: state.appLanguage, stats: state.environment.toolCallRepairStats,
            log: { line in await console.record(sessionID, line) })
        return .init(fence: repairFence, contract: input.instruction.contract,
            originalHuman: guidance.originalHumanPrompt, context: context, post: post,
            journal: { state.recordRouteJournalEntry($0) })
    }

    /// - Input: original routed human, retained role settings and this writer's physical fence.
    /// - Output: a child-only port for the genuinely enabled, explicitly assigned research role.
    /// - What: never use the visible picker, mutable role selection, ordinary fallback or a browser.
    /// - Dependencies: current saved-parent model routing and exact original writer admission.
    private func writerSubagentLauncher(_ input: RoutedToolTurnInput, fence: RoutedWriterDispatchFence)
        -> (@MainActor @Sendable (String, String) async -> String)? {
        guard let owner = input.guidanceOwner, let human = owner.originalHuman,
              let guidance = input.roleGuidance, let plan = guidance.plan,
              let registry = input.capturedWriterAuthorization?.registry, let routes = input.capturedRoleRoutes,
              let root = input.capturedWriterToolRoot, input.instruction.contract.tools.contains(.task),
              let domain = routes.requestContext.requestDomain else { return nil }
        // Capture Sendable values before the cross-actor closure. Never capture RoutedToolTurnInput.
        let mode = input.agentMode, contract = input.instruction.contract
        let allowsContext = owner.allowsCompiledContext, raw = guidance.originalHumanPrompt
        let state = view.appState, bridge = state.databaseBridge
        let research = CapturedRoutedResearchFence(routes: routes, observe: {
            guard fence.currentAfterDispatch(), state.databaseBridge === bridge,
                  let configuration = state.modelRoutingStore.configuration(
                    projectRoot: registry.owner.storedDirectory, sessionID: registry.owner.sessionID)
            else { return nil }
            return (configuration, state.roleTransportContext(agentMode: mode))
        })
        guard let research, let url = URL(string: research.target.baseURL) else { return nil }
        let target = research.target
        return { @MainActor description, prompt in
            guard research.isCurrent(),
                  let capture = CapturedSubagentGuidance(routedHuman: human, plan: plan,
                    originalHumanPrompt: raw, mode: mode, allowsCompiledContext: allowsContext,
                    contract: contract, registry: registry, research: research, bridge: bridge)
            else { return CapturedSubagentGuidance.unavailable }
            var context = SubagentRunner.Context(parentSessionID: registry.owner.sessionID,
                projectKey: registry.owner.storedProjectID, directory: registry.owner.storedDirectory, projectRoot: root,
                transport: .openAICompatible(baseURL: url, apiKey: target.apiKey ?? "", model: target.model),
                allowedTools: capture.allowedTools, quotaGate: state.environment.quotaGate,
                console: state.environment.console, toolServices: state.environment.toolServices)
            context.capturedGuidance = capture
            context.requestDomain = domain
            context.requestQuotaProviders = routes.requestContext.customProviders
            return await SubagentRunner.launch(description: description, prompt: prompt, context: context)
        }
    }

    /// - Input: exact captured provider/model/endpoint/key and actual agent mode.
    /// - Output: whether the provider catalog still resolves this same direct target.
    /// - What: key comparison is in memory only, never logged or persisted.
    /// - Dependencies: app-owned configured providers and original route resolver.
    private func guidedDirectRouteCurrent(_ target: RotationTarget, agentMode: AgentMode) -> Bool {
        let assignment = ModelAssignment(providerID: target.providerID, modelID: target.model)
        let kind = RoleTransportResolver.kind(for: assignment, context: view.appState.roleTransportContext(agentMode: agentMode))
        guard case .openAICompatible(let endpoint, let key, let model) = kind else { return false }
        return CapturedRoutedWriterRoutes.same(target, .init(providerID: assignment.providerID,
            baseURL: endpoint, apiKey: key, model: model))
    }

    /// - Input: original exact direct reader target.
    /// - Output: true only while the actual configured provider still owns that endpoint.
    /// - What: a visible model change is irrelevant; actual route replacement or disablement is not.
    /// - Dependencies: existing direct physical route validation against the live provider catalog.
    package func isCapturedReaderDirectRouteCurrent(_ target: RotationTarget) -> Bool {
        do {
            try DirectRequestDispatch.validate(target, custom: view.appState.customProviders,
                local: LocalProviderLogic.load(defaults: view.appState.defaults))
            return true
        } catch { return false }
    }

    /// - Input: original captured registered non-direct reader descriptor.
    /// - Output: true only for its still-configured route and original local connection.
    /// - What: no selected chat/model fallback, no writer or guided non-direct grant.
    /// - Dependencies: same app-owned catalog and captured connection witness.
    package func isCapturedReaderNonDirectRouteCurrent(_ target: CapturedRoutedNonDirectReaderRoute) -> Bool {
        target.matches(role: target.role, assignment: target.assignment,
            context: view.appState.roleTransportContext(agentMode: target.mode)) && target.connectionCurrent()
    }
}

/// Captures the same authorized last physical writer route until its tools and
/// final delivery settle. A late role reply cannot revive an invalidated human.
@MainActor
package final class RoutedWriterDispatchFence {
    private let targets: [RotationTarget]
    private let owner: @MainActor () -> Bool
    private let currentRoute: @MainActor (RotationTarget) -> Bool
    private var authorizedTarget: RotationTarget?
    private(set) var refusal: String?

    init(targets: [RotationTarget], owner: @escaping @MainActor () -> Bool,
         currentRoute: @escaping @MainActor (RotationTarget) -> Bool) {
        self.targets = targets
        self.owner = owner
        self.currentRoute = currentRoute
    }

    /// - Input: original writer/correction phase and persisted human witness.
    /// - Output: a sticky refusal once that exact owner is lost.
    /// - What: a later restored route cannot resurrect a rejected reply.
    /// - Dependencies: the presenter-owned exact human observation.
    func ownerCurrent() -> Bool {
        guard refusal == nil, !Task.isCancelled else { return false }
        guard owner() else {
            refusal = RoutedToolTurnInput.capturedOwnerRefusal
            return false
        }
        return true
    }

    /// - Input: actual target about to POST, including existing configured rotation.
    /// - Output: same captured target, or a local refusal without physical dispatch.
    /// - What: retain the most recent admitted target for subsequent tool decisions.
    /// - Dependencies: original target identity (including key) and live provider catalog.
    func authorize(_ target: RotationTarget) throws {
        guard ownerCurrent() else { throw DirectRouteInvalidated() }
        guard targets.contains(where: { CapturedRoutedWriterRoutes.same($0, target) }), currentRoute(target) else {
            refusal = RoutedToolTurnInput.capturedRouteRefusal
            throw DirectRouteInvalidated()
        }
        authorizedTarget = target
    }

    /// - Input: last physically authorized target, before a tool or final reply.
    /// - Output: exact owner and still-valid route, with no substitution.
    /// - What: a provider response alone never grants access after owner/route change.
    /// - Dependencies: authorize and the same retained presenter witness.
    func currentAfterDispatch() -> Bool {
        guard ownerCurrent() else { return false }
        guard let authorizedTarget, currentRoute(authorizedTarget) else {
            refusal = RoutedToolTurnInput.capturedRouteRefusal
            return false
        }
        return true
    }
}
