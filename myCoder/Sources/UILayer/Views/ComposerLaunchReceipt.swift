import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// First composer launch only. Optional task guidance never overrides this gate.
@MainActor
package final class ComposerLaunchReceipt {
    let bridge: DatabaseBridge
    let sessionID: String?
    let browserPanel: WebBrowserPanelConfig?
    let mimoClient: MimoServeClient
    private let owner: HeldDraft.Owner
    private let state: AppState
    private let token: UUID
    private let selectionEpoch: UInt64
    private let workspaceVisit: UUID
    private let feedVisit: UUID
    private let draftEpoch: UUID
    private let input: ComposerDraftSnapshot
    private let originalDraft: ComposerDraftSnapshot
    private let queuedEdit: Bool
    private let choice: LaunchChoice
    private let originalHumanEdit: Bool
    var boundFreshAPIEditor = false
    private var claimed = false
    private var consumedDraft = false
    private var committedWithoutSend = false
    private var freshStorageWitness: ComposerLaunchStorageWitness?
    private(set) var committed = false

    /// - Input: actual original composer, already held reservation and unchanged payload.
    /// - Output: one pre-detachment witness, or nil if owner or route is unresolved.
    /// - What: never derive authority from the later visible chat.
    /// - Dependencies: original storage, composer visits and actual transport resolver.
    init?(panel: ChatPanelView, sessionID: String?, predecessor: OrdinaryStoredHistoryScope?,
          token: UUID, input: ComposerDraftSnapshot, originalDraft: ComposerDraftSnapshot,
          originalHumanEdit: Bool = false) {
        self.originalHumanEdit = originalHumanEdit
        let state = panel.appState
        let bridge = state.databaseBridge
        guard let owner = HeldDraft.Owner(panel: panel, sessionID: sessionID, predecessor: predecessor),
              panel.isSettledOrdinaryPredecessorCurrent(predecessor, sessionID: sessionID),
              let choice = LaunchChoice(state) else { return nil }
        self.owner = owner
        self.state = state
        self.bridge = bridge
        self.sessionID = sessionID
        self.token = token
        browserPanel = state.webBrowserCast.config
        mimoClient = state.mimoClient
        selectionEpoch = state.sessionRecords.selectionEpoch
        workspaceVisit = state.tabs.workspaceSelectionGeneration
        feedVisit = panel.messageStore.partsHydrationVisitID
        draftEpoch = panel.draftEditorEpoch
        self.input = input
        self.originalDraft = originalDraft
        queuedEdit = panel.composerHoldsQueuedMessage
        self.choice = choice
    }

    var route: SendRoute { choice.route }

    /// - Input: live panel, exact original committed owner and project.
    /// - Output: permission to consider an ordinary local file edit only.
    /// - What: independent of optional guidance compilation. Never authorizes
    ///   a command, a new project, an automated turn or a different incarnation.
    /// - Dependencies: captured choice and persisted launch witness.
    func permitsProjectEdit(_ panel: ChatPanelView, scope: OrdinaryStoredHistoryScope, root: String) -> Bool {
        originalHumanEdit && committed && claimed && !queuedEdit && !Task.isCancelled
            && state === panel.appState && bridge === panel.appState.databaseBridge
            && choice.agent == .build && choice.context == .orchestrator
            && state.effectiveContextMode == .orchestrator && state.agentMode == .build
            && owner.workspaceRoot?.utf8.elementsEqual(root.utf8) == true
            && scope.owner.storedDirectory.utf8.elementsEqual(root.utf8)
            && scope.owner.storedProjectID.utf8.elementsEqual(root.utf8)
            && ownerForAppend(scope) != nil
    }
    /// - Input: exact detached payload, not a new user gesture.
    /// - Output: one initial claim only.
    /// - What: deny before any selected-route or tool-side effect.
    /// - Dependencies: original state and byte-exact payload.
    func claim(panel: ChatPanelView, text: String, files: [FileInfo], images: [ClipboardImage],
               sessionID: String?) -> Bool {
        guard !claimed, WorkspaceSceneSelectionScope.sameBytes(self.sessionID, sessionID),
              Self.same(input, text, files, images), matchesCurrent(panel) else { return false }
        claimed = true
        return true
    }

    /// - Input: actor state before a first preparation or append.
    /// - Output: original route, reservation, draft and owner remain current.
    /// - What: conservative denial, never replacement by another provider or chat.
    /// - Dependencies: retained receipt, original visits and actual live route.
    func current(_ panel: ChatPanelView) -> Bool { claimed && matchesCurrent(panel) }

    /// - Input: current actor state and originally retained receipt.
    /// - Output: all initial owner, route and reservation predicates still match.
    /// - What: pure validation shared by one-use claim and subsequent preparation checks.
    /// - Dependencies: original draft, storage and actual live route.
    private func matchesCurrent(_ panel: ChatPanelView) -> Bool {
        !Task.isCancelled && !committed && panel.pendingComposerLaunch === self
            && panel.appState === state && owner.current(panel)
            && state.sessionRecords.selectionEpoch == selectionEpoch
            && state.tabs.workspaceSelectionGeneration == workspaceVisit
            && panel.messageStore.partsHydrationVisitID == feedVisit && panel.draftEditorEpoch == draftEpoch
            && (sessionID == nil || state.environment.workspaceActivity.ownsReservation(sessionID, token: token,
                for: state.environment.turnPhases))
            && choice.matches(state) && matchesDraft(panel) && freshStorageCurrent()
    }

    /// - Input: freshly allocated session identifier and captured original unsaved owner.
    /// - Output: committed fresh session only; never a duplicate or a foreign project.
    /// - What: remote create responses cannot refresh an existing B row. Local creation shares this gate.
    /// - Dependencies: original prepared DB witness and the actual insert-only transaction.
    func createFreshSession(_ panel: ChatPanelView, id: String, title: String) throws -> String {
        guard sessionID == nil, current(panel), !state.sessions.contains(where: { $0.id == id })
        else { throw DatabaseError.duplicateEntry }
        let fresh = try bridge.db.insertFreshComposerSession(id: id, title: title, branch: owner.workspaceBranch,
            agentMode: choice.agent.rawValue, modelID: choice.selectedModel.isEmpty ? nil : choice.selectedModel,
            providerID: choice.provider.isEmpty ? nil : choice.provider, contextMode: choice.context.rawValue,
            owner: owner.storageWitness)
        freshStorageWitness = fresh.witness
        let session = ChatSession(id: id, title: title, directory: fresh.root, branch: owner.workspaceBranch,
            modelID: choice.selectedModel.isEmpty ? nil : choice.selectedModel,
            providerID: choice.provider.isEmpty ? nil : choice.provider, contextModeRaw: choice.context.rawValue)
        state.sessions.insert(session, at: 0)
        state.registerSessionInSidebar(session)
        return id
    }

    /// - Input: actual prepared owner after original session creation.
    /// - Output: same saved owner, or a newly persisted original unsaved project.
    /// - What: unsaved A must not inherit B during a remote creation await.
    /// - Dependencies: exact session/project bytes and SQLite generation.
    func acceptsPreparedOwner(_ scope: OrdinaryStoredHistoryScope?) -> Bool {
        guard let scope, scope.storage.generation == owner.generation else { return false }
        if let saved = owner.predecessor, scope.storage != saved.storage { return false }
        return ownerForAppend(scope) != nil
    }

    /// - Input: actual saved/fresh prepared owner.
    /// - Output: original physical witness for the same transactional human insert.
    /// - What: only a saved capture or the exact session inserted by this launch can publish.
    /// - Dependencies: original owner, freshly returned insert witness and exact storage check.
    func ownerForAppend(_ scope: OrdinaryStoredHistoryScope) -> ComposerLaunchStorageWitness? {
        let witness = owner.predecessor == nil ? freshStorageWitness : owner.storageWitness
        guard let witness, witness.belongs(to: scope.owner), scope.storage.generation == owner.generation
        else { return nil }
        do { return try bridge.db.isComposerLaunchStorageCurrent(witness) ? witness : nil }
        catch { return nil }
    }

    /// - Input: receipt's optional freshly committed room.
    /// - Output: false on replacement after session creation.
    /// - What: never recapture newly selected session by path.
    /// - Dependencies: same-transaction creation witness.
    private func freshStorageCurrent() -> Bool {
        guard let witness = freshStorageWitness else { return true }
        do { return try bridge.db.isComposerLaunchStorageCurrent(witness) }
        catch { return false }
    }

    /// - Input: original composer after its human row durably commits.
    /// - Output: whether the exact draft was consumed.
    /// - What: suppress implicit unscoped empty saves; any delayed persisted
    ///   clear/restoration is conditional on the physical saved owner and bytes.
    /// - Dependencies: one-use launch, current owner and owned draft writer.
    func consumeDraft(_ panel: ChatPanelView) -> Bool {
        guard claimed, current(panel) else { return false }
        consumedDraft = true
        panel.pointGuidePreferenceOverride = nil
        panel.isRestoringDraft = true
        defer { panel.isRestoringDraft = false }
        panel.messageText = ""
        panel.attachmentStore.clear()
        panel.restoreStashedDraftIfNeeded()
        let replacement = ChatDraftWriter.makeSnapshot(text: panel.messageText,
            images: panel.attachmentStore.attachedImages, files: panel.attachmentStore.attachedFiles)
        // onChange may be delivered after this actor hop. The exact resulting
        // snapshot must not enqueue another session-ID-only empty write then.
        panel.hydratedDraft = replacement
        guard owner.current(panel), choice.matches(state) else { return false }
        if let sessionID, state.environment.drafts.hasExplicitDatabaseOwner(bridge.db) {
            let admitted = ChatDraftWriter.makeSnapshot(text: input.text, images: input.images, files: input.files)
            let original = ChatDraftWriter.makeSnapshot(text: originalDraft.text,
                images: originalDraft.images, files: originalDraft.files)
            state.environment.drafts.replaceCommittedComposerDraft(sessionID: sessionID,
                owner: owner.storageWitness, expected: [admitted, original], replacement: replacement)
        }
        return true
    }

    /// - Input: original actual user append succeeded.
    /// - Output: retire preparation witness without affecting later queue or retry.
    /// - What: only a real append may consume the initial input.
    /// - Dependencies: exact pending instance.
    func appended(_ panel: ChatPanelView) {
        committed = true
        if panel.pendingComposerLaunch === self { panel.pendingComposerLaunch = nil }
    }

    /// - Input: physical authored row committed but exact acknowledgement failed.
    /// - Output: no launch, retain original input for explicit recovery.
    /// - What: remember the durable row without calling it sent or automatically retrying.
    /// - Dependencies: transactional human append outcome.
    func holdCommittedHuman() { committedWithoutSend = true }

    /// - Input: first detached task finished before its append.
    /// - Output: retained original draft, unchanged B, no retry.
    /// - What: retain only payload/owner when the original editor is no longer present.
    /// - Dependencies: current draft, existing queued-edit parking and original input.
    func finish(_ panel: ChatPanelView) {
        guard panel.pendingComposerLaunch === self else { return }
        panel.pendingComposerLaunch = nil
        guard !committed else { return }
        if owner.current(panel), matchesDraft(panel) {
            if !originalDraft.text.utf8.elementsEqual(input.text.utf8) {
                panel.messageText = originalDraft.text
                panel.saveDraftImmediately()
            }
        } else if !queuedEdit || consumedDraft {
            panel.heldComposerDrafts.append(.init(owner: owner, draft: originalDraft))
        }
        if !Task.isCancelled {
            panel.appState.shellActionNotice = committedWithoutSend
                ? L.t("The request was saved in its original chat but was not sent. Review it before sending again.")
                : L.t("The original chat or model changed. The draft was not sent.")
            panel.appState.shellActionNoticeTone = .warning
        }
    }

    /// - Input: current mounted composer and original payload.
    /// - Output: whether exact draft text/attachments remain.
    /// - What: reject a later edit instead of consuming it.
    /// - Dependencies: byte- and attachment-exact matcher.
    private func matchesDraft(_ panel: ChatPanelView) -> Bool {
        Self.same(input, panel.messageText, panel.attachmentStore.attachedFiles, panel.attachmentStore.attachedImages)
    }

    /// - Input: captured draft and current text/attachments.
    /// - Output: exact text bytes, attachment IDs, paths and image data.
    /// - What: do not substitute file or inline image input.
    /// - Dependencies: FileInfo, ClipboardImage and UTF-8.
    private static func same(_ draft: ComposerDraftSnapshot, _ text: String,
                             _ files: [FileInfo], _ images: [ClipboardImage]) -> Bool {
        draft.text.utf8.elementsEqual(text.utf8) && draft.files.count == files.count
            && draft.images.count == images.count && zip(draft.files, files).allSatisfy { pair in
                pair.0.id == pair.1.id && pair.0.name.utf8.elementsEqual(pair.1.name.utf8)
                    && pair.0.type == pair.1.type && WorkspaceSceneSelectionScope.sameBytes(pair.0.path, pair.1.path)
            } && zip(draft.images, images).allSatisfy { pair in
                pair.0.id == pair.1.id && pair.0.base64.utf8.elementsEqual(pair.1.base64.utf8)
                    && pair.0.mimeType.utf8.elementsEqual(pair.1.mimeType.utf8)
            }
    }

    /// Recovery only: holds no route, API key, or execution permission.
    @MainActor struct HeldDraft {
        let id = UUID()
        let owner: Owner
        let draft: ComposerDraftSnapshot

        /// - Input: original source and current destination.
        /// - Output: restore visibility only for the same original composer owner.
        /// - What: never overwrite a newer draft or publish into B.
        /// - Dependencies: saved chat/unsaved workspace and original storage.
        func canRestore(_ panel: ChatPanelView) -> Bool { owner.presentationMatches(panel) }

        /// - Input: current explicit restore destination and original owner.
        /// - Output: true only for the retained same saved/unsaved owner.
        /// - What: restoration must not use a passive stale UI predicate.
        /// - Dependencies: existing exact predecessor check.
        func revalidateRestore(_ panel: ChatPanelView) -> Bool { owner.current(panel) }

        @MainActor struct Owner {
            let bridge: DatabaseBridge
            let generation: DatabaseStartupReadReceipt
            let predecessor: OrdinaryStoredHistoryScope?
            let storageWitness: ComposerLaunchStorageWitness
            let sessionID: String?
            let workspaceID: String?
            let workspaceRoot: String?
            let workspaceBranch: String?

            init?(panel: ChatPanelView, sessionID: String?, predecessor: OrdinaryStoredHistoryScope?) {
                let state = panel.appState
                let bridge = state.databaseBridge
                guard (panel.messageStore.dbBridge as? DatabaseBridge) === bridge,
                      WorkspaceSceneSelectionScope.sameBytes(sessionID, panel.messageStore.currentSessionID),
                      WorkspaceSceneSelectionScope.sameBytes(sessionID, state.selectedSession?.id),
                      let generation = bridge.db.startupReadReceipt,
                      sessionID == nil || predecessor?.storage.generation == generation else { return nil }
                do {
                    storageWitness = try bridge.db.captureComposerLaunchStorage(scope: predecessor,
                        workspaceRoot: state.selectedWorkspace?.path, expectedGeneration: generation)
                } catch { return nil }
                self.bridge = bridge
                self.generation = generation
                self.predecessor = predecessor
                self.sessionID = sessionID
                workspaceID = state.selectedWorkspace?.id
                workspaceRoot = state.selectedWorkspace?.path
                workspaceBranch = state.selectedWorkspace?.branch
            }

            /// - Input: current selected composer and saved original identity.
            /// - Output: cheap exact bridge, generation and visible owner match.
            /// - What: avoid storage queries during view presentation.
            /// - Dependencies: prepared generation and bytewise identifiers.
            func presentationMatches(_ panel: ChatPanelView) -> Bool {
                let state = panel.appState
                return state.databaseBridge === bridge && (panel.messageStore.dbBridge as? DatabaseBridge) === bridge
                    && bridge.db.startupReadReceipt == generation
                    && WorkspaceSceneSelectionScope.sameBytes(sessionID, panel.messageStore.currentSessionID)
                    && WorkspaceSceneSelectionScope.sameBytes(sessionID, state.selectedSession?.id)
                    && WorkspaceSceneSelectionScope.sameBytes(workspaceID, state.selectedWorkspace?.id)
                    && WorkspaceSceneSelectionScope.sameBytes(workspaceRoot, state.selectedWorkspace?.path)
                    && WorkspaceSceneSelectionScope.sameBytes(workspaceBranch, state.selectedWorkspace?.branch)
            }

            /// - Input: current visible composer and retained predecessor.
            /// - Output: same owner with settled persisted predecessor.
            /// - What: no recovery or first launch across replacement owner.
            /// - Dependencies: presentationMatches and OrdinarySuccessorAdmission.
            func current(_ panel: ChatPanelView) -> Bool {
                guard presentationMatches(panel),
                      panel.isSettledOrdinaryPredecessorCurrent(predecessor, sessionID: sessionID) else { return false }
                do { return try bridge.db.isComposerLaunchStorageCurrent(storageWitness) }
                catch { return false }
            }
        }
    }
}

@MainActor
private struct LaunchChoice {
    let provider: String
    let selectedModel: String
    let model: String
    let variant: String
    let agent: AgentMode
    let context: ContextMode
    let effectiveContext: ContextMode
    let access: AccessLevel
    let routing: ModelRoutingConfiguration
    let parameters: ModelCallParameters
    let language: AppLanguage
    let interaction: PromptInteractionMode
    let providerRevision: Int
    let routingRevision: Int
    let internalAuthorityRevision: UUID?
    let servePort: Int
    let route: SendRoute
    let acp: CapturedACPSource?
    let roleKinds: [RoleTransportKind]
    let serveClient: MimoServeClient

    init?(_ state: AppState) {
        provider = state.selectedProviderID
        selectedModel = state.selectedModel
        model = state.effectiveSelectedModel()
        variant = state.selectedVariant
        agent = state.agentMode
        context = state.contextMode
        effectiveContext = state.effectiveContextMode
        access = state.effectiveAccessLevel
        routing = state.modelRoutingConfiguration
        parameters = ModelParameterResolver.parameters(for: model, defaults: state.defaults)
        language = state.appLanguage
        interaction = state.settings.interactionMode
        providerRevision = state.providerCatalogRevision
        routingRevision = state.modelRoutingRevision
        internalAuthorityRevision = ContextModeLogic.usesInternalPlanner(effectiveContext)
            ? state.environment.internalModels.authorityRevision : nil
        servePort = state.serverPort
        let local = LocalProviderLogic.load(defaults: state.defaults)
        route = Self.resolve(state, local)
        acp = CapturedACPSource.capture(route: route, providerID: provider, model: model, mode: agent,
            variant: variant.isEmpty ? nil : variant, parameters: parameters, custom: state.customProviders, local: local)
        roleKinds = Self.roles(state)
        serveClient = state.mimoClient
        guard (route != .none || routing.mode == .perRole), route != .acp || acp != nil else { return nil }
    }

    /// - Input: current original selection before physical preparation.
    /// - Output: exact previously selected route and parameters.
    /// - What: fail closed rather than inherit a new endpoint, account, mode or role.
    /// - Dependencies: actual direct/ACP/role route resolvers and owning database.
    func matches(_ state: AppState) -> Bool {
        guard provider.utf8.elementsEqual(state.selectedProviderID.utf8),
              selectedModel.utf8.elementsEqual(state.selectedModel.utf8),
              model.utf8.elementsEqual(state.effectiveSelectedModel().utf8),
              variant.utf8.elementsEqual(state.selectedVariant.utf8),
              agent == state.agentMode, context == state.contextMode,
              effectiveContext == state.effectiveContextMode, access == state.effectiveAccessLevel,
              Self.sameRouting(routing, state.modelRoutingConfiguration),
              Self.sameParameters(parameters, ModelParameterResolver.parameters(for: model, defaults: state.defaults)),
              language == state.appLanguage, interaction == state.settings.interactionMode,
              providerRevision == state.providerCatalogRevision, routingRevision == state.modelRoutingRevision,
              internalAuthorityRevision == nil || internalAuthorityRevision == state.environment.internalModels.authorityRevision
        else { return false }
        let local = LocalProviderLogic.load(defaults: state.defaults)
        guard Self.sameRoute(route, Self.resolve(state, local)) else { return false }
        if let acp {
            do { try acp.validate(custom: state.customProviders, local: local) }
            catch { return false }
        }
        if route == .mimoServe || roleKinds.contains(where: {
            if case .mimoServe = $0 { return true }
            return false
        }) {
            guard state.mimoClient === serveClient, state.serverPort == servePort else { return false }
        }
        let live = Self.roles(state)
        return roleKinds.count == live.count && zip(roleKinds, live).allSatisfy { Self.sameRole($0.0, $0.1) }
    }

    /// - Input: current original selected state and local catalog.
    /// - Output: resolved actual direct/ACP/Serve route.
    /// - What: one owning-bridge credential lookup; no dispatch.
    /// - Dependencies: SendRouteResolver.
    private static func resolve(_ state: AppState, _ local: [LocalProviderConfig]) -> SendRoute {
        SendRouteResolver.route(selectedProviderID: state.selectedProviderID, selectedModel: state.effectiveSelectedModel(),
            serverConnected: state.serverConnected, isACP: state.isSelectedACPProvider,
            customProviders: state.customProviders, localProviders: local,
            serverProviderIDs: state.serverProviders.map(\.id), credentialLookup: { provider in
                state.databaseBridge.getProviderAPIKey(providerId: provider.id)
                    ?? (provider.apiKey.isEmpty ? nil : provider.apiKey)
            })
    }

    /// - Input: current selected role configuration and original provider catalog.
    /// - Output: ordered effective role and rotation route identities.
    /// - What: deny on changed role transport rather than substitute another account.
    /// - Dependencies: RoleTransportResolver and ModelRouteResolver.
    private static func roles(_ state: AppState) -> [RoleTransportKind] {
        let routing = state.modelRoutingConfiguration
        let context = state.roleTransportContext()
        let resolver = ModelRouteResolver(configuration: routing, primary: state.primaryModelAssignment())
        let assignments = (routing.mode == .perRole ? ModelRole.allCases.compactMap { resolver.assignment(for: $0) } : [])
            + routing.rotation
        return assignments.map { RoleTransportResolver.kind(for: $0, context: context) }
    }

    /// - Input: two resolved route values.
    /// - Output: true only for identical route kind and exact endpoint/key/model bytes.
    /// - What: no canonical Unicode alias or credential substitution.
    /// - Dependencies: SendRoute and byte comparison.
    private static func sameRoute(_ a: SendRoute, _ b: SendRoute) -> Bool {
        switch (a, b) {
        case (.acp, .acp), (.mimoServe, .mimoServe), (.none, .none): return true
        case let (.openAICompatible(u1, k1, m1), .openAICompatible(u2, k2, m2)):
            return u1.utf8.elementsEqual(u2.utf8) && WorkspaceSceneSelectionScope.sameBytes(k1, k2)
                && m1.utf8.elementsEqual(m2.utf8)
        default: return false
        }
    }

    /// - Input: two resolved role transport values.
    /// - Output: exact same provider-specific route bytes and kind.
    /// - What: no replacement reader/writer transport.
    /// - Dependencies: RoleTransportKind and sameRoute.
    private static func sameRole(_ a: RoleTransportKind, _ b: RoleTransportKind) -> Bool {
        switch (a, b) {
        case (.unresolved, .unresolved): return true
        case let (.openAICompatible(u1, k1, m1), .openAICompatible(u2, k2, m2)):
            return sameRoute(.openAICompatible(baseURL: u1, apiKey: k1, model: m1),
                .openAICompatible(baseURL: u2, apiKey: k2, model: m2))
        case let (.acp(u1, k1, m1), .acp(u2, k2, m2)):
            return u1.utf8.elementsEqual(u2.utf8) && k1.utf8.elementsEqual(k2.utf8) && m1.utf8.elementsEqual(m2.utf8)
        case let (.mimoServe(m1, p1), .mimoServe(m2, p2)):
            return m1.utf8.elementsEqual(m2.utf8) && p1.utf8.elementsEqual(p2.utf8)
        default: return false
        }
    }

    /// - Input: original and current model parameters.
    /// - Output: equal parameters and exact system prompt bytes.
    /// - What: no later instruction replacement.
    /// - Dependencies: ModelCallParameters and UTF-8.
    private static func sameParameters(_ a: ModelCallParameters, _ b: ModelCallParameters) -> Bool {
        a == b && WorkspaceSceneSelectionScope.sameBytes(a.systemPrompt, b.systemPrompt)
    }

    /// - Input: two original role assignments.
    /// - Output: same exact provider/model and parameters.
    /// - What: refuse canonical aliases for separate accounts.
    /// - Dependencies: ModelAssignment and sameParameters.
    private static func sameAssignment(_ a: ModelAssignment, _ b: ModelAssignment) -> Bool {
        a.providerID.utf8.elementsEqual(b.providerID.utf8) && a.modelID.utf8.elementsEqual(b.modelID.utf8)
            && a.parameters == b.parameters && WorkspaceSceneSelectionScope.sameBytes(a.parameters.systemPrompt, b.parameters.systemPrompt)
    }

    /// - Input: two complete role/rotation configurations.
    /// - Output: equal roles and ordered byte-identical assignments.
    /// - What: no later configured role or fallback added to original launch.
    /// - Dependencies: ModelRoutingConfiguration.
    private static func sameRouting(_ a: ModelRoutingConfiguration, _ b: ModelRoutingConfiguration) -> Bool {
        guard a == b, a.assignments.count == b.assignments.count, a.rotation.count == b.rotation.count else { return false }
        return a.assignments.allSatisfy { role, value in b.assignments[role].map { sameAssignment(value, $0) } == true }
            && zip(a.rotation, b.rotation).allSatisfy { sameAssignment($0.0, $0.1) }
    }
}
