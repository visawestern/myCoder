import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Only the exact mounted Plan visit consumes one read-only result. No
/// proposal is presented as permission or as a second approval question.
@MainActor
struct ReviewedStrategyPlanPanel: View {
    @EnvironmentObject private var appState: AppState
    @Environment(WorkspaceSceneSelectionPresentation.self) private var scene: WorkspaceSceneSelectionPresentation?
    @Environment(WorkspacePanelVisibilityPresentation.self) private var panel: WorkspacePanelVisibilityPresentation?
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @ObservedObject var store: ExpectedTaskStore
    @State private var refreshID = UUID()
    @State private var activeRead: UUID?
    @State private var displayedRead: ReadKey?
    @State private var snapshot: ReviewedStrategyPlanSnapshot?
    @State private var sharedSnapshot: SharedActiveProjectPlanSnapshot?
    @State private var unavailable = false
    @State private var sharedUnavailable = false

    init(store: ExpectedTaskStore) { self.store = store }

    private struct ReadKey: Equatable {
        let scope: WorkspaceSceneSelectionScope
        let owner: OrdinaryStoredHistoryOwner
        let bridgeIdentity: ObjectIdentifier
        let generation: DatabaseStartupReadReceipt
        let backendVisit: WorkspaceSceneBackendVisit
        let sceneID: UUID?
        let presentationID: UUID?
        let sceneVisit: UUID?
        let sceneRevision: UUID?
        let completed: [UUID]
        let acceptedRevisionEpoch: UUID?
        let sharedProjectEpochs: [UUID]
        let acceptedReceipt: StrategyPlanAcceptanceReceipt?
        let acceptanceStorage: LocalCommandStorageStamp?
        let refreshID: UUID
    }

    private var offered: ReadKey? {
        let bridge = appState.databaseBridge, backend = appState.workspaceSceneBackendSelection
        let scope = backend.scope
        guard let session = scope.chatID, !session.isEmpty,
              let root = scope.projectPath, root.hasPrefix("/"), root != "/",
              scope.chatDirectory?.utf8.elementsEqual(root.utf8) == true,
              store.ownsDatabase(bridge), let generation = bridge.db.startupReadReceipt,
              WorkspaceSceneSelectionPresentation.admitsActiveBackend(scene: scene, sceneID: sceneID,
                  panel: panel, backend: backend, bridge: bridge) else { return nil }
        let completed = store.tasks(for: session).filter {
            $0.status == .done && $0.sessionID.utf8.elementsEqual(session.utf8)
                && $0.childSessionID != nil && $0.verifySessionID != nil
        }.map(\.id).sorted { $0.uuidString < $1.uuidString }
        let owner = OrdinaryStoredHistoryOwner(sessionID: session, storedProjectID: root, storedDirectory: root)
        let publication = store.reviewedPlanAcceptance(for: session).flatMap { item in
            item.owner.scope.owner == owner && item.owner.scope.storage.generation == generation ? item : nil
        }
        let entries = store.reviewedPlanAcceptancePublications.values.map {
            SharedProjectPlanRefreshLogic.Entry(owner: $0.owner.scope.owner,
                generation: $0.owner.scope.storage.generation, epoch: $0.epoch)
        }
        let sharedEpochs = SharedProjectPlanRefreshLogic.epochs(root: root, generation: generation, entries: entries)
        return .init(scope: scope, owner: owner,
            bridgeIdentity: ObjectIdentifier(bridge), generation: generation, backendVisit: appState.workspaceSceneBackendVisit,
            sceneID: sceneID, presentationID: panel?.livePresentationID, sceneVisit: scene?.selection?.visitID,
            sceneRevision: scene?.selection?.sourceRevision, completed: completed,
            acceptedRevisionEpoch: publication?.epoch, sharedProjectEpochs: sharedEpochs,
            acceptedReceipt: publication?.receipt,
            acceptanceStorage: publication?.owner.scope.storage, refreshID: refreshID)
    }

    var body: some View {
        let offered = offered
        let appearance = PassiveRenderAppearance(theme: appState.appTheme, language: appState.appLanguage)
        let labels = ReviewedStrategyPlanLabels.localized(appearance.language)
        let sharedLabels = SharedActiveProjectPlanLabels.localized(appearance.language)
        VStack(alignment: .leading, spacing: 6) {
            if let offered, displayedRead == offered,
               unavailable || snapshot?.proposals.isEmpty == false || snapshot?.hasOlderCandidates == true
                   || offered.acceptedReceipt != nil || sharedSnapshot?.revisionID != nil || sharedUnavailable {
                Button {
                    guard self.offered == offered else { return }
                    refreshID = UUID()
                } label: {
                    Text(verbatim: sharedLabels.refresh)
                }
                .buttonStyle(HandCursorButtonStyle())
                .interfaceFont(size: 10)
                .foregroundColor(appearance.color(\.textMuted))
                ReviewedPlanGraphPresentation(proposals: snapshot, shared: sharedSnapshot,
                    expectedReceipt: offered.acceptedReceipt, acceptanceStorage: offered.acceptanceStorage,
                    sharedUnavailable: sharedUnavailable, appearance: appearance)
                if unavailable {
                    Text(verbatim: labels.unavailable).interfaceFont(size: 10)
                        .foregroundColor(appearance.color(\.textMuted))
                } else if let snapshot {
                    ForEach(snapshot.proposals) { proposal in
                        ReviewedStrategyPlanProposalView(proposal: proposal, appearance: appearance)
                    }
                    if snapshot.hasOlderCandidates {
                        Text(verbatim: labels.older).interfaceFont(size: 10)
                            .foregroundColor(appearance.color(\.textMuted))
                    }
                }
            }
        }
        .task(id: offered) { await read(offered) }
        .onDisappear { retire() }
    }

    /// - Input: one exact captured Plan presentation key.
    /// - Output: its bounded read-only SQL result only if the same visit is still mounted.
    /// - What: no async adoption of successor chat, bridge, generation or scene.
    /// - Dependencies: prepared exact history scope, cancellation and local request UUID.
    private func read(_ key: ReadKey?) async {
        guard key == offered, !Task.isCancelled else { return }
        retire()
        guard let key else { return }
        let id = UUID(), bridge = appState.databaseBridge
        activeRead = id
        let scope: OrdinaryStoredHistoryScope
        let physical: ComposerLaunchStorageWitness
        do {
            // This one bounded indexed owner capture precedes the first await.
            // The immutable witness is retained through both asynchronous reads.
            scope = try bridge.db.readOrdinaryHistoryScope(sessionID: key.owner.sessionID,
                expectedDirectory: key.owner.storedDirectory, expectedGeneration: key.generation)
            guard current(key, id: id), scope.owner == key.owner else { return }
            physical = try bridge.db.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil,
                expectedGeneration: key.generation)
        } catch {
            failRead(key, id: id)
            return
        }
        guard current(key, id: id), physical.belongs(to: key.owner) else { return }
        do {
            // Only this exact selected chat reads its own proposal history.
            let result = try await bridge.prepareReviewedStrategyPlanProposals(scope: scope, expectedOwner: physical)
            guard current(key, id: id), result.owner == key.owner, result.storage == scope.storage else { return }
            snapshot = result
        } catch {
            guard current(key, id: id) else { return }
            unavailable = true
        }
        guard current(key, id: id) else { return }
        do {
            // The independent shared graph is not conditional on an original proposal or acceptance receipt.
            let result = try await bridge.prepareSharedActiveProjectPlan(scope: scope, expectedOwner: physical)
            guard current(key, id: id), result.owner == key.owner, result.storage == scope.storage else { return }
            sharedSnapshot = result
        } catch {
            guard current(key, id: id) else { return }
            sharedUnavailable = true
        }
        guard current(key, id: id) else { return }
        do {
            guard try bridge.db.isComposerLaunchStorageCurrent(physical) else {
                failRead(key, id: id)
                return
            }
        } catch {
            failRead(key, id: id)
            return
        }
        guard current(key, id: id) else { return }
        displayedRead = key
    }

    /// - Input: failed physical owner check and the original request.
    /// - Output: no private or project data from a retired same-ID owner.
    /// - What: a fresh explicit refresh may begin a new read, but a late result cannot mint a new witness.
    /// - Dependencies: exact local read key and request UUID.
    private func failRead(_ key: ReadKey, id: UUID) {
        guard current(key, id: id) else { return }
        snapshot = nil
        sharedSnapshot = nil
        unavailable = true
        sharedUnavailable = true
        displayedRead = key
    }

    /// - Input: originally admitted exact read and per-mount request.
    /// - Output: current display ownership, never action authorization.
    /// - What: reject disappearance, A→B→A and replacement bridge/generation before publication.
    /// - Dependencies: current SwiftUI selection, task cancellation, local UUID.
    private func current(_ key: ReadKey, id: UUID) -> Bool {
        !Task.isCancelled && activeRead == id && offered == key
    }

    /// - Input: disappeared or newly offered read.
    /// - Output: no stale snapshot or pending publication.
    /// - What: retire only this view's read, not stored evidence.
    /// - Dependencies: SwiftUI-owned state.
    private func retire() {
        activeRead = nil
        displayedRead = nil
        snapshot = nil
        sharedSnapshot = nil
        unavailable = false
        sharedUnavailable = false
    }
}

/// Real disclosure content, fed only by typed read DTO. The optional mounted
/// port observes the same production Button and exact displayed Text labels.
@MainActor
package struct ReviewedStrategyPlanProposalView: View {
    let proposal: ReviewedStrategyPlanProposal
    let appearance: PassiveRenderAppearance
    let controlReceipt: MountedControlReceiptPort?
    @State private var expanded = false

    package init(proposal: ReviewedStrategyPlanProposal, appearance: PassiveRenderAppearance,
                 controlReceipt: MountedControlReceiptPort? = nil) {
        self.proposal = proposal
        self.appearance = appearance
        self.controlReceipt = controlReceipt
    }

    private var labels: ReviewedStrategyPlanLabels { .localized(appearance.language) }
    private var prefix: String { "strategy.proposal." + proposal.id }

    package var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                expanded.toggle()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .interfaceFont(size: 10)
                        .accessibilityHidden(true)
                    Text(verbatim: labels.title).interfaceFont(size: 11, weight: .semibold)
                }
                .foregroundColor(appearance.color(\.textPrimary))
            }
            .mountedControlButtonStyle(prefix + ".toggle", port: controlReceipt)
            let status = proposal.status == .currentBase ? labels.currentBase : labels.historicalBase
            line(status, id: "status")
            if expanded { details }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.color(\.surface), in: RoundedRectangle(cornerRadius: 5))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            line(labels.notice, id: "notice")
            line(labels.base + " " + String(proposal.baseVersion) + ": " + proposal.baseRevisionID, id: "base")
            line(labels.worker + ": " + proposal.workerID, id: "worker")
            line(labels.verifier + ": " + proposal.verifierID, id: "verifier")
            line("SHA-256: " + proposal.candidateDigest, id: "digest")
            if !proposal.change.additions.isEmpty {
                Text(verbatim: labels.added).interfaceFont(size: 10, weight: .semibold)
                ForEach(Array(proposal.change.additions.enumerated()), id: \.offset) { index, step in
                    VStack(alignment: .leading, spacing: 3) {
                        line(step.key + ": " + step.title, id: "step.\(index).title")
                        line(step.detail, id: "step.\(index).detail")
                        if !step.acceptance.isEmpty {
                            line(labels.criteria + ":\n" + step.acceptance.joined(separator: "\n"), id: "step.\(index).criteria")
                        }
                        if !step.dependsOn.isEmpty {
                            line(labels.dependencies + ": " + step.dependsOn.joined(separator: ", "), id: "step.\(index).dependencies")
                        }
                    }
                }
            }
            if !proposal.change.prerequisites.isEmpty {
                Text(verbatim: labels.prerequisite).interfaceFont(size: 10, weight: .semibold)
                ForEach(Array(proposal.change.prerequisites.enumerated()), id: \.offset) { index, prerequisite in
                    line(prerequisite.pendingTask + " ← " + prerequisite.newRequirement, id: "prerequisite.\(index)")
                }
            }
        }
    }

    /// - Input: one semantic label or inert exact typed field.
    /// - Output: full selectable text, wrapped within existing Plan panel width.
    /// - What: never execute, parse markup, hide acceptance details or truncate typed diffs.
    /// - Dependencies: explicit appearance and optional actual mounted receipt.
    private func line(_ text: String, id: String) -> some View {
        Text(verbatim: text)
            .interfaceFont(size: 10)
            .foregroundColor(appearance.color(\.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .mountedControlReceipt(prefix + "." + id, text: text, port: controlReceipt)
    }
}
