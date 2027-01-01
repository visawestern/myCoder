import SwiftUI
import MyCoderStorage
import AppKit

/// Evidence collected for one direct-send turn. Kept as a value so the
/// collection stage can live in its own module without widening the send
/// function past the 600-line budget.
package struct DirectSendContextCollection {
    package var pointContextRecords: [FileIndexRecord] = []
    package var projectMemories: [ProjectMemoryChunk] = []
    package var taskLedger: TaskLedger?
    package var contextWarning: String?
    package var localPlan: LocalQueryPlanResult?
    package var preparedBoard: ContextBoard?
    package var impactReport: ImpactReport?
    package var impactTimedOut = false
    package var pointSources: [PointTaskEvent] = []
    package var recordedCollection: RecordedContextCollectionFact?
}

extension ChatPanelView {
    /// - Input: exact captured direct preparation, original human text and bounded local plan.
    /// - Output: the orchestrator's assignment, or the unchanged request in other modes.
    /// - What: retrieve only preceding same-owner authored implementation evidence for strategy review.
    /// - Dependencies: captured settled predecessor, bounded Storage reader, OrchestratorWorkOrder.
    func directOrchestratorAssignment(prepared: DirectSendPreparationResult, text: String,
                                      plan: LocalQueryPlan?) async -> String {
        guard prepared.collectionMode == .orchestrator else { return text }
        var researchSubject: String?
        if OrchestratorWorkOrder.challengesApproach(text), let scope = prepared.ordinaryPredecessorScope,
           prepared.sendSessionID?.utf8.elementsEqual(scope.owner.sessionID.utf8) == true,
           isSettledOrdinaryPredecessorCurrent(scope, sessionID: prepared.sendSessionID) {
            do {
                if let prior = try await appState.databaseBridge.preparePreviousTaskGuidanceHuman(
                    scope: scope, currentUserID: prepared.appendedUserMessageID, currentPrompt: text),
                   isSettledOrdinaryPredecessorCurrent(scope, sessionID: prepared.sendSessionID),
                   !OrchestratorWorkOrder.challengesApproach(prior), OrchestratorWorkOrder.isImplementationBrief(prior) {
                    researchSubject = prior
                }
            } catch {
                // The order explicitly reports unavailable original requirements; never substitute unrelated history.
                researchSubject = nil
            }
        }
        return OrchestratorWorkOrder.compose(text, plan: plan, priorRequirements: researchSubject)
    }

    /// Collects index/memory/ledger/board/planner/impact evidence for a turn.
    /// Returns plain values; the caller owns presentation and history building.
    /// - Input: `projectRoot` — String, `hasProject` — Bool, `needsContextPrep` — Bool, `sendSessionID` — String?, `turnSessionID` — String?, `agentMode` — AgentMode, `priorTurnsForContext` — [ChatHistoryBuilder.Turn], `text` — String, `focusFiles` — [String]
    /// - Output: DirectSendContextCollection
    /// - What: Collects index/memory/ledger/board/planner/impact evidence for a turn. Returns plain values; the caller owns presentation and history building.
    /// - Dependencies: `AgentMode`, `ChatHistoryBuilder`, `Turn`, `DirectSendContextCollection`, `FileIndexRecord`, `ProjectMemoryChunk`
    package func collectDirectSendContext(
        projectRoot: String,
        hasProject: Bool,
        needsContextPrep: Bool,
        sendSessionID: String?,
        turnSessionID: String?,
        agentMode: AgentMode,
        priorTurnsForContext: [ChatHistoryBuilder.Turn],
        text: String,
        focusFiles: [String] = [],
        capturedMode: ContextMode? = nil,
        recordingOwner: ContextCollectionRecordingOwner? = nil,
        retryTurn: TurnPhaseCenter.Turn? = nil,
        projectContinuationHandoff: ProjectContinuationHandoff? = nil,
        ordinaryPredecessorScope: OrdinaryStoredHistoryScope? = nil
    ) async -> DirectSendContextCollection {
        let pointContextProjectRoot = projectRoot
        let hasProjectForContext = hasProject
        var pointContextRecords: [FileIndexRecord] = []
        var projectMemories: [ProjectMemoryChunk] = []
        var taskLedger: TaskLedger?
        var contextWarning: String?
        // The whole context collection — index, memory, ledger, board, planner,
        // impact, compilation — shares one five-minute ceiling (user directive
        // 2026-11-08). Every stage below spends from what is left of it, so
        // the stages can no longer add up to more than five minutes.
        let contextCollectionStartedAt = Date()
        // This is precisely the existing isPointContextEnabled getter at its
        // decision point. Saving its value never changes the predicate.
        let observedMode = capturedMode ?? appState.effectiveContextMode
        var pointSources: [PointTaskEvent] = []
        let enterPointCollection = ContextModeLogic.collectsPointContext(observedMode)
            && hasProjectForContext && needsContextPrep
        let recordedCollection: RecordedContextCollectionFact?
        if let recordingOwner,
           recordingOwner.visit == contextCollectionRecordingVisit(sessionID: sendSessionID, projectRoot: projectRoot) {
            recordedCollection = .init(mode: observedMode, enteredPointCollection: enterPointCollection,
                                       observedAt: contextCollectionStartedAt)
        } else {
            recordedCollection = nil
        }
        if observedMode != .normal, !hasProjectForContext, needsContextPrep,
           let owner = recordingOwner, let session = sendSessionID {
            do {
                pointSources = try await activePointSources(owner: owner, session: session, root: "")
                taskLedger = PointMaterialPreparation.ledger(session: session, root: "",
                    goal: appState.sessionGoal(forSession: session), sources: pointSources)
            } catch {
                contextWarning = L.t(AppLocalizationKey.locLedgerFailed)
            }
        }
        if enterPointCollection {
            await MainActor.run { appState.beginContextCompilation(sessionID: sendSessionID) }
            await MainActor.run {
                appState.setContextStage(
                    ContextStageLogLogic.line(for: .index),
                    sessionID: sendSessionID
                )
                appState.startContextAction(
                    key: ContextAssemblyLogLogic.indexKey,
                    title: ContextAssemblyLogLogic.title(for: .index),
                    request: ContextActionText.indexRequest(projectRoot: pointContextProjectRoot),
                    processing: ContextStageLogLogic.line(for: .index),
                    sessionID: sendSessionID
                )
            }
            if ordinaryPredecessorScope?.owner.storedDirectory.utf8.elementsEqual(pointContextProjectRoot.utf8) == true {
                pointContextRecords = await Self.recordsForPointContext(projectPath: pointContextProjectRoot,
                                                                         database: appState.databaseBridge.db)
            }
            await MainActor.run {
                appState.finishContextAction(
                    key: ContextAssemblyLogLogic.indexKey,
                    result: ContextActionText.indexResult(fileCount: pointContextRecords.count),
                    status: pointContextRecords.isEmpty ? .warning : .done,
                    sessionID: sendSessionID
                )
            }
            // Memory lives in the project database. A read failure must be
            // visible: sending without the facts the user saved would answer
            // from a wrong assumption.
            await MainActor.run {
                appState.setContextStage(
                    ContextStageLogLogic.line(
                        for: .memory,
                        detail: ContextActionText.memoryStageDetail(fileCount: pointContextRecords.count)
                    ),
                    sessionID: sendSessionID
                )
                appState.startContextAction(
                    key: ContextAssemblyLogLogic.memoryKey,
                    title: ContextAssemblyLogLogic.title(for: .memory),
                    request: ContextActionText.memoryRequest(projectRoot: pointContextProjectRoot),
                    processing: ContextStageLogLogic.line(for: .memory),
                    sessionID: sendSessionID
                )
            }
            let memory = await DirectSendMemoryPreparation.collect(
                projectPath: pointContextProjectRoot,
                sessionID: recordingOwner == nil || ordinaryPredecessorScope == nil ? nil : sendSessionID,
                database: appState.databaseBridge,
                excludingUserID: recordingOwner.flatMap { String(data: $0.messageID, encoding: .utf8) },
                generation: recordingOwner?.visit.generation,
                preparedStorage: ordinaryPredecessorScope,
                visibleMessages: {
                    guard let recordingOwner, recordingOwner.visit == contextCollectionRecordingVisit(
                        sessionID: sendSessionID, projectRoot: pointContextProjectRoot) else { return [] }
                    return messageStore.messages(in: sendSessionID)
                }
            )
            projectMemories = PointMaterialPreparation.relevant(memory.chunks, to: text)
            contextWarning = memory.warning
            await MainActor.run {
                appState.finishContextAction(
                    key: ContextAssemblyLogLogic.memoryKey,
                    result: memory.journalResult,
                    status: memory.journalStatus,
                    sessionID: sendSessionID
                )
            }

            // The current ledger projects scoped, explicitly retained task facts.
            let ledgerSessionID = sendSessionID ?? ""
            if !ledgerSessionID.isEmpty {
                await MainActor.run {
                    appState.startContextAction(
                        key: ContextAssemblyLogLogic.ledgerKey,
                        title: ContextActionText.ledgerTitle,
                        request: ContextActionText.ledgerRequest(
                            sessionID: ledgerSessionID,
                            goal: appState.sessionGoal(forSession: ledgerSessionID)),
                        processing: ContextActionText.ledgerProcessing,
                        sessionID: sendSessionID
                    )
                }
                if let owner = recordingOwner, owner.visit == contextCollectionRecordingVisit(
                    sessionID: sendSessionID, projectRoot: pointContextProjectRoot) {
                    do {
                        pointSources = try await activePointSources(owner: owner, session: ledgerSessionID,
                                                                    root: pointContextProjectRoot)
                    } catch {
                        contextWarning = [contextWarning, L.t(AppLocalizationKey.locLedgerFailed)]
                            .compactMap { $0 }.joined(separator: "\n")
                    }
                }
                taskLedger = PointMaterialPreparation.ledger(
                    session: ledgerSessionID, root: pointContextProjectRoot,
                    goal: appState.sessionGoal(forSession: ledgerSessionID), sources: pointSources)
                // F5 (owner 2026-12-12, «все пункты панели шагов»): на первом
                // ходе чата состояния задачи ещё нет — это норма, а не сбой;
                // жёлтый шаг пугал на каждом новом чате.
                let ledgerOutcome = ContextAssemblyLogLogic.ledgerResult(
                    summary: taskLedger?.summaryText,
                    isFirstTurn: priorTurnsForContext.isEmpty)
                await MainActor.run {
                    appState.finishContextAction(
                        key: ContextAssemblyLogLogic.ledgerKey,
                        result: ledgerOutcome.0,
                        status: ledgerOutcome.1,
                        sessionID: sendSessionID
                    )
                }
            }
        }
        // The optional local planner runs before compilation and only widens
        // the deterministic plan: it names entities from a bounded list, and
        // any failure is reported as a fallback instead of blocking the send.
        var localPlan: LocalQueryPlanResult?
        var preparedBoard: ContextBoard?
        if ContextModeLogic.usesInternalPlanner(observedMode),
           hasProjectForContext, needsContextPrep {
            // Board building extracts symbols/imports/tokens from every indexed
            // file — heavy CPU on the main actor froze the UI for seconds at
            // send start (user report 2026-10-30). Build it off-main and under
            // what is left of the shared collection budget.
            let boardBudget = ContextCollectionBudget.stageBudget(
                ownLimit: ImpactBudget.defaultBudget,
                startedAt: contextCollectionStartedAt
            )
            let recordsForContext = pointContextRecords
            let board: ContextBoard? = await ImpactBudget.runSync(budget: .seconds(boardBudget)) {
                ContextBoardBuilder.build(
                    projectPath: pointContextProjectRoot,
                    records: recordsForContext
                )
            }
            preparedBoard = board
            // The local planner runs a local model and can take seconds — run
            // it off the main actor so the UI stays responsive while it works
            // (user directive 2026-10-29, §16.2).
            await MainActor.run {
                appState.setContextStage(
                    ContextStageLogLogic.line(for: .planning),
                    sessionID: sendSessionID
                )
                appState.startContextAction(
                    key: ContextAssemblyLogLogic.planningKey,
                    title: ContextAssemblyLogLogic.title(for: .planning),
                    request: PointContextQueryLogic.requestSummary(for: text),
                    processing: ContextStageLogLogic.line(for: .planning),
                    sessionID: sendSessionID
                )
            }
            // M1: in per-role routing mode the planner runs on the .planning
            // role's model (nil in single mode keeps the internal model).
            let planningComplete = routedPlanningComplete(agentMode: agentMode, sessionID: sendSessionID)
            // Await the async service directly so Stop cancels its transport and backoff.
            localPlan = await TurnContextPlanningService.plan(
                message: text,
                board: board ?? ContextBoard(projectPath: pointContextProjectRoot,
                                             entries: [],
                                             builtAt: Date()),
                memories: projectMemories,
                records: recordsForContext,
                priorTurns: priorTurnsForContext,
                ledger: taskLedger,
                focusFiles: ContextFocusFiles.boardPaths(
                    focusFiles,
                    board: board ?? ContextBoard(projectPath: pointContextProjectRoot, entries: [], builtAt: Date()),
                    projectRoot: pointContextProjectRoot),
                graphRead: .owned(database: appState.databaseBridge.db, scope: ordinaryPredecessorScope),
                retries: reviewRetries(sessionID: sendSessionID, turn: retryTurn),
                complete: planningComplete,
                admitDispatch: { @MainActor in
                    guard await isProjectContinuationHandoffCurrent(projectContinuationHandoff) else { return false }
                    return isSettledOrdinaryPredecessorCurrent(ordinaryPredecessorScope, sessionID: sendSessionID)
                }
            )
            let planningOutcome = ContextAssemblyLogLogic.planningResult(localPlan)
            await MainActor.run {
                appState.finishContextAction(
                    key: ContextAssemblyLogLogic.planningKey,
                    result: planningOutcome.0,
                    status: planningOutcome.1,
                    sessionID: sendSessionID
                )
            }
        }
        // Harness pass: a structural change ("хранилище переехало", "раздел
        // больше не нужен") must arrive with its reverse edges and the
        // questions that force a decision on each one. Deterministic host
        // work over the code graph — the internal model only widens the plan.
        var impactReport: ImpactReport?
        var impactTimedOut = false
        if enterPointCollection {
            await MainActor.run {
                appState.setContextStage(
                    ContextStageLogLogic.line(for: .impact),
                    sessionID: sendSessionID
                )
                appState.startContextAction(
                    key: ContextAssemblyLogLogic.impactKey,
                    title: ContextAssemblyLogLogic.title(for: .impact),
                    request: PointContextQueryLogic.requestSummary(for: text),
                    processing: ContextStageLogLogic.line(for: .impact),
                    sessionID: sendSessionID
                )
            }
            let impactQuery = PointContextQueryLogic.bounded(
                message: text,
                plan: ContextQueryPlanner.plan(for: text)
            ).searchText
            // Бюджет обязателен: report() переиндексирует проект синхронно и
            // без предела. Живой прогон 2026-11-04 (чат FF5D0A17) встал на
            // этой стадии и ход не дал ответа вообще. Проход — необязательные
            // улики: по истечении бюджета идём дальше с тем графом, что есть.
            let impactRoot = pointContextProjectRoot
            let impactDatabase = appState.databaseBridge.db
            let impactScope = ordinaryPredecessorScope
            let impactIntent = localPlan?.plan?.intent
            let impactTerms = (localPlan?.plan?.terms ?? []) + (localPlan?.plan?.symbols ?? []) + (localPlan?.plan?.files ?? [])
            let messageText = text
            // The impact pass gets what is left of the shared five-minute
            // collection budget — not its own full 300 s on top of the stages
            // that already ran (user directive 2026-11-08).
            let impactBudget = ContextCollectionBudget.stageBudget(
                ownLimit: ImpactBudget.defaultBudget,
                startedAt: contextCollectionStartedAt
            )
            let impactResult: ImpactReport?? = await ImpactBudget.runSync(budget: .seconds(impactBudget)) { () -> ImpactReport? in
                do {
                    if let impactScope,
                       let report = try ImpactAnalyzer.reportFromExistingGraph(scope: impactScope,
                           database: impactDatabase, projectPath: impactRoot, message: messageText,
                           query: impactQuery, intent: impactIntent, semanticTerms: impactTerms) {
                        return report
                    }
                    return ImpactAnalyzer.analyze(message: messageText, seeds: [], graph: .empty, intent: impactIntent)
                } catch {
                    return ImpactAnalyzer.analyze(message: messageText, seeds: [], graph: .empty,
                                                  intent: impactIntent)
                }
            }
            impactReport = impactResult ?? nil
            impactTimedOut = impactResult == nil
            let impactOutcome = ContextAssemblyLogLogic.impactResult(impactReport, timedOut: impactTimedOut)
            await MainActor.run {
                appState.finishContextAction(
                    key: ContextAssemblyLogLogic.impactKey,
                    result: impactOutcome.0,
                    status: impactOutcome.1,
                    sessionID: sendSessionID
                )
            }
        }
        return DirectSendContextCollection(
            pointContextRecords: pointContextRecords,
            projectMemories: projectMemories,
            taskLedger: taskLedger,
            contextWarning: contextWarning,
            localPlan: localPlan,
            preparedBoard: preparedBoard,
            impactReport: impactReport,
            impactTimedOut: impactTimedOut,
            pointSources: pointSources,
            recordedCollection: recordedCollection
        )
    }
}
