import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// One expected-task assessment owns an exact saved chat and its current selection visit.
/// No UI selection, route or provider is looked up by a delayed callback as a substitute.
@MainActor
final class ExpectedTaskOwnerAdmission {
    let scope: OrdinaryStoredHistoryScope
    let bridge: DatabaseBridge
    let visit: WorkspaceSceneBackendVisit
    let task: ExpectedTask
    let route: ExpectedTaskOwnerRoute
    let persisted: ComposerLaunchStorageWitness
    let mode: AgentMode
    let worker: ExpectedTaskWorkerRoute?
    private let view: ChatPanelView
    private let routes: OwnedInternalReviewRoutes
    private let store: InternalModelStore
    private var retired = false
    private var claim: UUID?

    /// - Input: current selected owner and directive, before a model/index read.
    /// - Output: exact owned assessment/transport, or nil rather than using another chat.
    /// - What: hold the captured physical storage, route, visit and internal reviewer domain.
    /// - Dependencies: expectedTaskOwnerRoute, composer witness and exact saved routing.
    static func capture(view: ChatPanelView, task: ExpectedTask, status: ExpectedTask.Status) -> ExpectedTaskOwnerAdmission? {
        guard let snapshot = view.expectedTaskOwnerSnapshot(task: task, status: status),
              let routes = view.captureOwnedInternalReviewRoutes() else { return nil }
        return ExpectedTaskOwnerAdmission(view: view, task: task, snapshot: snapshot, routes: routes)
    }

    private init(view: ChatPanelView, task: ExpectedTask, snapshot: ExpectedTaskOwnerSnapshot,
                 routes: OwnedInternalReviewRoutes) {
        self.view = view
        self.task = task
        self.scope = snapshot.scope
        self.bridge = snapshot.bridge
        self.persisted = snapshot.persisted
        self.route = snapshot.route
        self.mode = snapshot.mode
        self.worker = snapshot.worker
        self.visit = snapshot.visit
        self.store = view.appState.environment.internalModels
        self.routes = routes
    }

    /// - Input: original captured task and immutable physical owner.
    /// - Output: denial-only persisted task mutation/child owner.
    /// - What: write transitions for the same original task, not whatever route is now visible.
    /// - Dependencies: retained scope, composer witness and exact saved route.
    var persistedTaskOwner: ExpectedTaskChildOwner {
        .init(scope: scope, persisted: persisted, taskID: task.id, authoredText: task.text,
              createdAtSeconds: Int64(task.createdAt.timeIntervalSince1970), route: route)
    }

    /// - Input: the exact originally captured directive.
    /// - Output: whether this caller obtained its unique in-memory assessment claim.
    /// - What: claim before any planner awaits or publishes a result.
    /// - Dependencies: ExpectedTaskStore.claimAssessment.
    func begin() -> Bool {
        guard claim == nil else { return false }
        claim = view.appState.environment.expectedTasks.claimAssessment(task, owner: persistedTaskOwner)
        return claim != nil
    }

    /// - Input: no new owner.
    /// - Output: current original assessment claim, independent from selection retirement.
    /// - What: an old callback cannot hold or mutate a later assessor.
    /// - Dependencies: ExpectedTaskStore.ownsAssessment.
    var ownsClaim: Bool {
        guard let claim else { return false }
        return view.appState.environment.expectedTasks.ownsAssessment(task.id, claim: claim)
    }

    /// - Input: original live planner admission.
    /// - Output: its exact current assessment nonce; no global or later-claim fallback.
    /// - What: bind original strategy consent to the held dispatcher handle.
    /// - Dependencies: the one-time assessment claim.
    var strategyAssessmentClaim: UUID? { ownsClaim ? claim : nil }

    /// - Input: its own claim only.
    /// - Output: no value.
    /// - What: finish the exact nonce, idempotently, without releasing a successor.
    /// - Dependencies: ExpectedTaskStore.finishAssessment.
    func finish() {
        guard let claim else { return }
        view.appState.environment.expectedTasks.finishAssessment(task.id, claim: claim)
        self.claim = nil
    }

    /// - Input: expected current task state at this specific assessment boundary.
    /// - Output: sticky authorization; an old A→B→A visit can never revive.
    /// - What: compare the actual saved session incarnation, model, worker route and original task.
    /// - Dependencies: the captured DB scope, active task row, visit and retained model domain.
    func current(_ status: ExpectedTask.Status) -> Bool {
        guard !retired, !Task.isCancelled, ownsClaim,
              view.appState.workspaceSceneBackendVisit == visit,
              view.appState.databaseBridge === bridge,
              view.appState.environment.internalModels === store,
              let fresh = view.expectedTaskOwnerSnapshot(task: task, status: status),
              fresh.visit == visit, fresh.scope.owner == scope.owner, fresh.scope.storage == scope.storage,
              fresh.persisted == persisted, fresh.route == route, fresh.mode == mode,
              ExpectedTaskWorkerRoute.same(worker, fresh.worker),
              view.ownedInternalReviewRoutesCurrent(routes) else {
            retired = true
            return false
        }
        return true
    }

    /// - Input: the admitted worker's captured origin, not whatever chat is now visible.
    /// - Output: whether its original active persisted task and route still exist.
    /// - What: background work may continue through the same captured route; cancellation/revocation deny a new physical request.
    /// - Dependencies: exact stored task, storage witness and saved worker configuration.
    func workerCurrent() -> Bool {
        let expectedTasks = view.appState.environment.expectedTasks
        guard !Task.isCancelled, ownsClaim, view.appState.databaseBridge === bridge,
              expectedTasks.ownsDatabase(bridge),
              let active = expectedTasks.tasks(for: task.sessionID).first(where: { $0.id == task.id }),
              active.sessionID.utf8.elementsEqual(task.sessionID.utf8),
              active.text.utf8.elementsEqual(task.text.utf8),
              [.runningParallel, .verifying].contains(active.status) else { return false }
        do {
            guard try bridge.db.isComposerLaunchStorageCurrent(persisted),
                  try bridge.db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
                    authoredText: task.text, status: active.status) == route else { return false }
            let current = ExpectedTaskWorkerRoute.capture(view: view, scope: scope, route: route, mode: mode)
            return worker != nil && ExpectedTaskWorkerRoute.same(worker, current)
        } catch { return false }
    }

    /// - Input: actual original task now committed done and retained worker provider configuration.
    /// - Output: true only for the same live original assessment and checked terminal parent.
    /// - What: no late approval borrowed from a changed route or successor assessment.
    /// - Dependencies: same DB, original owner and exact worker catalog route.
    func strategyAcceptanceCurrent() -> Bool {
        let expectedTasks = view.appState.environment.expectedTasks
        guard !Task.isCancelled, ownsClaim, view.appState.databaseBridge === bridge,
              expectedTasks.ownsDatabase(bridge),
              let done = expectedTasks.task(id: task.id), done.status == .done,
              expectedTasks.isCommittedCurrent(done, owner: persistedTaskOwner) else { return false }
        let currentWorker = ExpectedTaskWorkerRoute.capture(view: view, scope: scope, route: route, mode: mode)
        return worker != nil && ExpectedTaskWorkerRoute.same(worker, currentWorker)
    }

    /// - Input: the planner's actual text-only request.
    /// - Output: response only from a retained owned internal-model route; otherwise cancellation.
    /// - What: no global fallback, fence every provider retry and the final physical POST.
    /// - Dependencies: OwnedInternalReviewRoutes, InternalModelRunner.
    func complete(_ messages: [DirectChatMessage]) async throws -> String {
        guard current(.assessing) else { throw CancellationError() }
        let ownedRoutes = routes
        let result = try await InternalModelRunner.complete(messages: messages, store: store,
            completer: { request in try await ownedRoutes.complete(request, authorizeDispatch: {
                guard self.current(.assessing) else { throw CancellationError() }
            }) }, routeResolver: { ownedRoutes.route(for: $0) },
            admitDispatch: { @MainActor in self.current(.assessing) })
        guard current(.assessing) else { throw CancellationError() }
        return result
    }
}

struct ExpectedTaskOwnerSnapshot {
    let scope: OrdinaryStoredHistoryScope
    let bridge: DatabaseBridge
    let visit: WorkspaceSceneBackendVisit
    let persisted: ComposerLaunchStorageWitness
    let route: ExpectedTaskOwnerRoute
    let mode: AgentMode
    let worker: ExpectedTaskWorkerRoute?
}

/// Retain the actual worker destination/credential in memory; never log these values.
@MainActor
struct ExpectedTaskWorkerRoute {
    let providerID: String
    let model: String
    let url: URL
    let key: String
    let requestDomain: RoleRequestDomain?
    let quotaProviders: [CustomProvider]

    /// - Input: two captured direct destinations (nil explicitly means unsupported).
    /// - Output: exact same route identity, including credentials and model bytes.
    /// - What: prevent normalized aliases or a changed endpoint from reviving an old assessment.
    /// - Dependencies: UTF-8 and Foundation.URL.
    static func same(_ lhs: Self?, _ rhs: Self?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (a?, b?):
            return a.providerID.utf8.elementsEqual(b.providerID.utf8)
                && a.model.utf8.elementsEqual(b.model.utf8)
                && a.url.absoluteString.utf8.elementsEqual(b.url.absoluteString.utf8)
                && a.key.utf8.elementsEqual(b.key.utf8)
        default: return false
        }
    }

    /// - Input: original project/chat and primary from the persisted task owner.
    /// - Output: exact supported direct research destination or nil; never use published routing.
    /// - What: resolve only one unambiguous provider from the owner's settings snapshot.
    /// - Dependencies: exactOwnedConfiguration, RoleTransportResolver.
    static func capture(view: ChatPanelView, scope: OrdinaryStoredHistoryScope,
                        route: ExpectedTaskOwnerRoute, mode: AgentMode) -> Self? {
        let state = view.appState
        let root = scope.owner.storedProjectID == ChatSession.standaloneProjectKey ? "" : scope.owner.storedDirectory
        guard let config = state.modelRoutingStore.exactOwnedConfiguration(projectRoot: root,
            sessionID: scope.owner.sessionID) else { return nil }
        let primary = ModelAssignment(providerID: route.providerID, modelID: route.modelID)
        let resolver = ModelRouteResolver(configuration: config, primary: primary)
        guard let target = resolver.assignment(for: .research), target.isComplete else { return nil }
        let context = state.roleTransportContext(agentMode: mode)
        guard exactCatalogTarget(target, context: context),
              case .openAICompatible(let baseURL, let key, let model) =
                RoleTransportResolver.kind(for: target, context: context),
              model.utf8.elementsEqual(target.modelID.utf8), let url = URL(string: baseURL),
              let scheme = url.scheme, ["http", "https"].contains(scheme.lowercased()), url.host != nil
        else { return nil }
        return .init(providerID: target.providerID, model: model, url: url, key: key ?? "",
                     requestDomain: context.requestDomain, quotaProviders: context.customProviders)
    }

    /// - Input: chosen assignment and the immutable provider catalog snapshot.
    /// - Output: exactly one matching direct provider and its byte-exact model.
    /// - What: refuse ambiguous canonical aliases rather than silently substituting a provider.
    /// - Dependencies: RoleTransportContext, CustomProvider and LocalProviderConfig.
    private static func exactCatalogTarget(_ target: ModelAssignment, context: RoleTransportContext) -> Bool {
        let custom = context.customProviders.filter { $0.id == target.providerID }
        let local = context.localProviders.filter { $0.id == target.providerID }
        guard custom.count + local.count == 1 else { return false }
        if let item = custom.first {
            return item.id.utf8.elementsEqual(target.providerID.utf8)
                && item.models.contains { $0.utf8.elementsEqual(target.modelID.utf8) }
        }
        guard let item = local.first else { return false }
        return item.id.utf8.elementsEqual(target.providerID.utf8)
            && item.models.contains { $0.utf8.elementsEqual(target.modelID.utf8) }
    }
}

extension ChatPanelView {
    /// - Input: task and exact expected persisted status.
    /// - Output: immutable selected/feed/DB owner, physical storage and saved model.
    /// - What: no hidden task can use a visible project's paths, primary model or worker route.
    /// - Dependencies: ExpectedTaskIntakeLogic, bounded saved task/owner readers.
    @MainActor func expectedTaskOwnerSnapshot(task: ExpectedTask, status: ExpectedTask.Status) -> ExpectedTaskOwnerSnapshot? {
        let bridge = appState.databaseBridge
        let store = appState.environment.expectedTasks
        guard !Task.isCancelled, store.ownsDatabase(bridge),
              let session = appState.selectedSession, session.id.utf8.elementsEqual(task.sessionID.utf8),
              messageStore.currentSessionID?.utf8.elementsEqual(task.sessionID.utf8) == true,
              (messageStore.dbBridge as? DatabaseBridge) === bridge,
              appState.effectiveContextMode == .orchestrator,
              let saved = store.tasks(for: task.sessionID).first(where: { $0.id == task.id }),
              saved.sessionID.utf8.elementsEqual(task.sessionID.utf8),
              saved.text.utf8.elementsEqual(task.text.utf8), saved.status == status,
              let generation = bridge.db.startupReadReceipt else { return nil }
        let visit = appState.workspaceSceneBackendVisit
        do {
            let scope = try bridge.db.readOrdinaryHistoryScope(sessionID: task.sessionID,
                expectedDirectory: session.directory, expectedGeneration: generation)
            guard ExpectedTaskIntakeLogic.visibleOwnerMatches(taskSessionID: task.sessionID,
                selected: session, feedSessionID: messageStore.currentSessionID,
                workspace: appState.selectedWorkspace, owner: scope.owner),
                let route = try bridge.db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
                    authoredText: task.text, status: status),
                ExpectedTaskIntakeLogic.savedRouteMatches(route, selected: session,
                    providerID: appState.selectedProviderID, modelID: appState.effectiveSelectedModel()) else { return nil }
            let persisted = try bridge.db.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil,
                expectedGeneration: generation)
            let mode = appState.agentMode
            let worker = ExpectedTaskWorkerRoute.capture(view: self, scope: scope, route: route, mode: mode)
            guard appState.workspaceSceneBackendVisit == visit else { return nil }
            return .init(scope: scope, bridge: bridge, visit: visit, persisted: persisted,
                         route: route, mode: mode, worker: worker)
        } catch { return nil }
    }
}
