#if DEBUG
import Foundation
import SQLite
import Synchronization
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

extension NativeMountedRoutedTaskGuidanceTests {
    private enum ComposerLaunchRace: CaseIterable, Equatable, Sendable {
        case provider, roleMode, variant, agentMode, owner, ownerABA, stopped
    }

    @Test("Immediate mounted composer rejects changed selection before detached preparation and never writes the other chat",
          arguments: ComposerLaunchRace.allCases)
    private func mountedComposerLaunchRace(scenario: ComposerLaunchRace) async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .plan, rolesUseTools: false) {
            panel, state, store, defaults, provider, chat, foreign in
            let db = state.databaseBridge.db
            let phases = state.environment.turnPhases
            try #require(db.isInMemory && !state.isLoading && !state.isCompilingContext)
            state.modelRoutingConfiguration = .init(mode: .single)
            let file = FileInfo(name: "synthetic.txt", type: .unknown, path: "/synthetic/no-file-access.txt")
            let image = ClipboardImage(base64: "AAAA", mimeType: "image/png")
            let text = "Original synthetic A request"
            panel.messageText = text
            panel.attachmentStore.replaceFiles([file])
            panel.attachmentStore.replaceImages([image])
            let original = try db.getMessagesBySession(sessionId: chat.id)
            let foreignBefore = try db.getMessagesBySession(sessionId: foreign.id)

            // No await between accepted actual composer gesture and the
            // mutation: its detached task cannot enter MainActor beforehand.
            try #require(panel.sendMessageWithAdmission(origin: .composerHuman) == .accepted)
            let task = try #require(panel.currentTask)
            try #require(panel.pendingComposerLaunch != nil)
            #expect(panel.messageText == text)
            switch scenario {
            case .provider:
                state.selectedProviderID = "synthetic-absent-provider-B"
            case .roleMode:
                state.modelRoutingConfiguration = .init(mode: .perRole, rolesUseTools: false)
            case .variant:
                state.selectedVariant = "fixture-variant-B"
            case .agentMode:
                state.agentMode = .compose
            case .owner, .ownerABA:
                state.selectedSession = foreign
                store.currentSessionID = foreign.id
                if scenario == .ownerABA {
                    state.selectedSession = chat
                    store.currentSessionID = chat.id
                } else {
                    panel.messageText = "New unrelated B draft"
                    panel.attachmentStore.replaceFiles([])
                    panel.attachmentStore.replaceImages([])
                }
            case .stopped:
                task.cancel()
            }
            await task.value
            #expect(panel.pendingComposerLaunch == nil)
            #expect(!state.environment.workspaceActivity.hasReservation(chat.id, for: phases))
            #expect(phases.turn(for: chat.id) == nil && phases.turn(for: foreign.id) == nil)
            #expect(try db.getMessagesBySession(sessionId: chat.id).map(\.id) == original.map(\.id))
            #expect(try db.getMessagesBySession(sessionId: foreign.id).map(\.id) == foreignBefore.map(\.id))
            if scenario == .owner {
                #expect(panel.messageText != text)
                let held = try #require(panel.heldComposerDrafts.first)
                #expect(held.draft.text == text)
                #expect(held.draft.files.map(\.id) == [file.id] && held.draft.images.map(\.id) == [image.id])
                #expect(!held.canRestore(panel))
                panel.restoreHeldComposerDraft(held.id)
                #expect(panel.heldComposerDrafts.contains(where: { $0.id == held.id }))
            } else {
                let inComposer = panel.messageText == text
                    && panel.attachmentStore.attachedFiles.map(\.id) == [file.id]
                    && panel.attachmentStore.attachedImages.map(\.id) == [image.id]
                let retained = panel.heldComposerDrafts.contains { held in
                    held.draft.text == text && held.draft.files.map(\.id) == [file.id]
                        && held.draft.images.map(\.id) == [image.id]
                }
                #expect(inComposer || retained)
            }
        }
    }

    @Test("Unchanged exact mounted composer claim reaches actual preparation once and consumes only its original draft")
    private func mountedComposerLaunchUnchanged() async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .plan, rolesUseTools: false) {
            panel, state, store, _, provider, chat, foreign in
            state.modelRoutingConfiguration = .init(mode: .single)
            let text = "Synthetic original A"
            panel.messageText = text
            let scope = try #require(try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id))
            let activity = state.environment.workspaceActivity
            let phases = state.environment.turnPhases
            let token = try #require(activity.reserve(chat.id, for: phases))
            defer { activity.release(chat.id, token: token) }
            let draft = ComposerDraftSnapshot(text: text, files: [], images: [])
            let receipt = try #require(ComposerLaunchReceipt(panel: panel, sessionID: chat.id, predecessor: scope,
                token: token, input: draft, originalDraft: draft))
            panel.pendingComposerLaunch = receipt
            try #require(receipt.claim(panel: panel, text: text, files: [], images: [], sessionID: chat.id))
            #expect(!receipt.claim(panel: panel, text: text, files: [], images: [], sessionID: chat.id))
            let result = await panel.prepareDirectSendTurn(text: text, files: [], images: [], agentModeOverride: nil,
                retryPlan: nil, existingUserMessageID: nil, explicitSessionID: chat.id,
                capturedPredecessor: scope, composerLaunch: receipt)
            let prepared = try #require(result)
            #expect(prepared.capturedRoute.primary?.providerID == provider.id)
            #expect(prepared.sendSessionID == chat.id && receipt.committed && panel.pendingComposerLaunch == nil)
            #expect(panel.messageText.isEmpty)
            let db = state.databaseBridge.db
            #expect(try db.getMessagesBySession(sessionId: chat.id).filter { $0.role == "user" }.map(\.content) == [text])
            #expect(try db.getMessagesBySession(sessionId: foreign.id).isEmpty)
            // Only actual intake/preparation was exercised, no provider request.
            #expect(phases.turn(for: chat.id) == nil)
        }
    }
}

private final class ComposerLaunchSessionWire: URLProtocol {
    struct State: Sendable {
        var responseID = ""
        var createPosts = 0
    }
    static let state = Mutex(State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.path == "/session", request.httpMethod == "POST" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let id = Self.state.withLock { value in value.createPosts += 1; return value.responseID }
        do {
            let data = try JSONSerialization.data(withJSONObject: ["id": id, "slug": "synthetic",
                "projectID": "irrelevant-server-fixture", "directory": "/synthetic-remote", "title": "Collision title"])
            guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
            else { throw URLError(.badServerResponse) }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }

    override func stopLoading() {}
}

extension NativeMountedRoutedTaskGuidanceTests {
    @Test("Actual physical human insert refusal retains the original durable composer draft and sends nothing")
    private func mountedComposerLaunchWriteRefusal() async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .plan, rolesUseTools: false) {
            panel, state, _, _, _, chat, foreign in
            state.modelRoutingConfiguration = .init(mode: .single)
            let db = state.databaseBridge.db
            let connection = try #require(db.db)
            try connection.run("""
                CREATE TRIGGER composer_launch_fixture_human_refusal BEFORE INSERT ON messages
                WHEN NEW.role='user' BEGIN SELECT RAISE(ABORT,'synthetic composer insert refused'); END
                """)
            let text = "Original A retained across actual SQLite failure"
            let image = ClipboardImage(base64: "AAAA", mimeType: "image/png")
            let file = FileInfo(name: "keep.txt", type: .unknown, path: "/synthetic/keep.txt")
            panel.messageText = text
            panel.attachmentStore.replaceFiles([file])
            panel.attachmentStore.replaceImages([image])
            let snapshot = ChatDraftWriter.makeSnapshot(text: text, images: [image], files: [file])
            try #require(try db.setSessionDraft(sessionId: chat.id, text: snapshot.text,
                attachmentsJSON: snapshot.attachmentsJSON))
            let scope = try #require(try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id))
            let activity = state.environment.workspaceActivity
            let phases = state.environment.turnPhases
            let token = try #require(activity.reserve(chat.id, for: phases))
            defer { activity.release(chat.id, token: token) }
            let draft = ComposerDraftSnapshot(text: text, files: [file], images: [image])
            let receipt = try #require(ComposerLaunchReceipt(panel: panel, sessionID: chat.id, predecessor: scope,
                token: token, input: draft, originalDraft: draft))
            panel.pendingComposerLaunch = receipt
            try #require(receipt.claim(panel: panel, text: text, files: [file], images: [image], sessionID: chat.id))
            let result = await panel.prepareDirectSendTurn(text: text, files: [file], images: [image], agentModeOverride: nil,
                retryPlan: nil, existingUserMessageID: nil, explicitSessionID: chat.id,
                capturedPredecessor: scope, composerLaunch: receipt)
            #expect(result == nil && !receipt.committed)
            receipt.finish(panel)
            let stored = try db.getSessionDraft(sessionId: chat.id)
            #expect(stored.text == snapshot.text && stored.attachmentsJSON == snapshot.attachmentsJSON)
            #expect(try db.getMessagesBySession(sessionId: chat.id).isEmpty)
            #expect(try db.getMessagesBySession(sessionId: foreign.id).isEmpty)
            #expect(phases.turn(for: chat.id) == nil)
            let retained = panel.heldComposerDrafts.contains { $0.draft.text == text }
            #expect(panel.messageText == text || retained)
        }
    }

    @Test("Remote unsaved collision cannot update B; actual insert-only storage also rejects an unseen existing ID")
    private func mountedComposerFreshCollision() async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .plan, rolesUseTools: false) {
            panel, state, store, _, _, _, foreign in
            let db = state.databaseBridge.db
            let root = try #require(state.selectedWorkspace?.path)
            let generation = try #require(db.startupReadReceipt)
            let project = try db.captureComposerLaunchStorage(scope: nil, workspaceRoot: root, expectedGeneration: generation)
            let hiddenID = "unseen-" + UUID().uuidString
            try db.insertSession(id: hiddenID, projectId: root, title: "Hidden original", directory: root,
                modelId: "hidden-model", providerId: "hidden-provider")
            #expect(throws: (any Error).self) {
                try db.insertFreshComposerSession(id: hiddenID, title: "Collision title", branch: nil,
                    agentMode: "plan", modelID: "bad-model", providerID: "bad-provider", contextMode: "normal", owner: project)
            }
            let hidden = try #require(try db.getAllSessionsAcrossProjects().first { $0.id == hiddenID })
            #expect(hidden.title == "Hidden original" && hidden.modelId == "hidden-model" && hidden.providerId == "hidden-provider")
            let before = try #require(try db.getAllSessionsAcrossProjects().first { $0.id == foreign.id })

            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ComposerLaunchSessionWire.self]
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            ComposerLaunchSessionWire.state.withLock { $0 = .init(responseID: foreign.id) }
            let client = MimoServeClient(host: "composer-launch-fixture.invalid", port: 1, session: session)
            state.mimoClient = client
            state.serverConnectionManager = MimoServeConnectionManager(client: client)
            state.modelRoutingConfiguration = .init(mode: .single)
            state.selectedSession = nil
            store.currentSessionID = nil
            state.serverProviders = [.init(id: "synthetic-serve", name: "Fixture", models: ["fixture": .init(id: "fixture")])]
            state.selectedProviderID = "synthetic-serve"
            state.selectedModel = "fixture"
            state.serverConnected = true
            defer { state.serverConnected = false }
            let text = "Synthetic unsaved A"
            panel.messageText = text
            let phases = state.environment.turnPhases
            let token = try #require(state.environment.workspaceActivity.reserve(nil, for: phases))
            let draft = ComposerDraftSnapshot(text: text, files: [], images: [])
            let receipt = try #require(ComposerLaunchReceipt(panel: panel, sessionID: nil, predecessor: nil,
                token: token, input: draft, originalDraft: draft))
            panel.pendingComposerLaunch = receipt
            try #require(receipt.claim(panel: panel, text: text, files: [], images: [], sessionID: nil))
            let result = await panel.prepareSessionBeforeAppending(route: .mimoServe, title: text,
                sessionID: nil, composerLaunch: receipt)
            #expect(result == nil)
            #expect(ComposerLaunchSessionWire.state.withLock { $0.createPosts } == 1)
            let after = try #require(try db.getAllSessionsAcrossProjects().first { $0.id == foreign.id })
            #expect(after.title == before.title && after.modelId == before.modelId && after.providerId == before.providerId)
            #expect(after.directory == before.directory && after.projectId == before.projectId)
            #expect(try db.getMessagesBySession(sessionId: foreign.id).isEmpty)
            receipt.finish(panel)
        }
    }

    @Test("Unsaved launch detects original project registry incarnation changed without UI navigation")
    private func mountedComposerFreshProjectReplaced() async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .plan, rolesUseTools: false) {
            panel, state, store, _, _, _, _ in
            let db = state.databaseBridge.db
            let root = try #require(state.selectedWorkspace?.path)
            state.modelRoutingConfiguration = .init(mode: .single)
            state.selectedSession = nil
            store.currentSessionID = nil
            let text = "Original unsaved A before registry replacement"
            panel.messageText = text
            let token = try #require(state.environment.workspaceActivity.reserve(nil, for: state.environment.turnPhases))
            let input = ComposerDraftSnapshot(text: text, files: [], images: [])
            let receipt = try #require(ComposerLaunchReceipt(panel: panel, sessionID: nil, predecessor: nil,
                token: token, input: input, originalDraft: input))
            panel.pendingComposerLaunch = receipt
            let connection = try #require(db.db)
            try connection.run("UPDATE projects SET stable_id = ? WHERE id = ? COLLATE BINARY", UUID().uuidString, root)
            #expect(!receipt.claim(panel: panel, text: text, files: [], images: [], sessionID: nil))
            receipt.finish(panel)
            #expect(panel.heldComposerDrafts.contains { $0.draft.text == text } || panel.messageText == text)
        }
    }
}

extension NativeMountedRoutedTaskGuidanceTests {
    private enum ComposerStorageRace: CaseIterable, Equatable, Sendable {
        case savedReplacement, freshReplacement, ownerMutationInsideInsert
    }

    @Test("Human transaction rejects replaced original saved/fresh owner and rolls back owner mutation during INSERT",
          arguments: ComposerStorageRace.allCases)
    private func mountedComposerTransactionalOwner(scenario: ComposerStorageRace) async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .plan, rolesUseTools: false) {
            _, state, _, _, _, chat, foreign in
            let db = state.databaseBridge.db
            let connection = try #require(db.db)
            let root = try #require(state.selectedWorkspace?.path)
            let generation = try #require(db.startupReadReceipt)
            let witness: ComposerLaunchStorageWitness
            let scope: OrdinaryStoredHistoryScope
            let targetID: String
            switch scenario {
            case .savedReplacement:
                targetID = chat.id
                scope = try db.readOrdinaryHistoryScope(sessionID: targetID, expectedDirectory: root,
                    expectedGeneration: generation)
                witness = try db.captureComposerLaunchStorage(scope: scope, workspaceRoot: root,
                    expectedGeneration: generation)
                // Same owner tuple, replacement row. This is neither scheduler
                // timing nor changed path. Existing ordinary scope stays equal.
                try connection.run("DELETE FROM main.sessions WHERE id=? COLLATE BINARY", targetID)
                try db.insertSession(id: targetID, projectId: root, title: "Replacement", directory: root)
                let replaced = try db.readOrdinaryHistoryScope(sessionID: targetID, expectedDirectory: root,
                    expectedGeneration: generation)
                #expect(replaced.owner == scope.owner)
                #expect(try !db.isComposerLaunchStorageCurrent(witness))
            case .freshReplacement:
                let original = try db.captureComposerLaunchStorage(scope: nil, workspaceRoot: root,
                    expectedGeneration: generation)
                targetID = "fresh-" + UUID().uuidString
                let fresh = try db.insertFreshComposerSession(id: targetID, title: "Fresh A", branch: nil,
                    agentMode: "plan", modelID: "synthetic", providerID: "synthetic", contextMode: "normal", owner: original)
                witness = fresh.witness
                scope = try db.readOrdinaryHistoryScope(sessionID: targetID, expectedDirectory: fresh.root,
                    expectedGeneration: generation)
                try #require(witness.belongs(to: scope.owner))
                try #require(try db.isComposerLaunchStorageCurrent(witness))
                try connection.run("UPDATE main.sessions SET created_at=created_at+1 WHERE id=? COLLATE BINARY", targetID)
                #expect(try !db.isComposerLaunchStorageCurrent(witness))
            case .ownerMutationInsideInsert:
                targetID = chat.id
                try connection.run("""
                    CREATE TRIGGER composer_fixture_owner_change AFTER INSERT ON messages
                    WHEN NEW.role='user' BEGIN
                        UPDATE projects SET stable_id='synthetic-replacement'
                        WHERE id=(SELECT project_id FROM sessions WHERE id=NEW.session_id);
                    END
                    """)
                scope = try db.readOrdinaryHistoryScope(sessionID: targetID, expectedDirectory: root,
                    expectedGeneration: generation)
                witness = try db.captureComposerLaunchStorage(scope: scope, workspaceRoot: root,
                    expectedGeneration: generation)
                try #require(try db.isComposerLaunchStorageCurrent(witness))
            }
            let text = "This original human must never reach a replacement"
            let human = Message(role: .user, content: text,
                parts: MessagePartsBuilder.displayParts(text: text, images: []))
            // Deliberately call the transactional layer directly: an outer
            // UI predicate cannot prove its inner owner was still current.
            #expect(throws: QueuedHumanAppendError.staleOwner) {
                try state.databaseBridge.commitNewQueuedHuman(human, scope: scope, composerOwner: witness)
            }
            #expect(try db.getMessagesBySession(sessionId: targetID).isEmpty)
            #expect(try db.getMessagesBySession(sessionId: foreign.id).isEmpty)
            if scenario == .ownerMutationInsideInsert {
                #expect(try db.isComposerLaunchStorageCurrent(witness), "The trigger's replacement must roll back with the denied insert")
            }
        }
    }
}

extension NativeMountedRoutedTaskGuidanceTests {
    private enum ComposerDraftRace: CaseIterable, Sendable {
        case unchanged, sameIDReplacement, newerPersisted, newerWriterEdit, protectedLaterSameBytes, ownerMutationDuringUpdate
    }

    @Test("Paused composer clear compares original physical owner and exact draft bytes, never clears newer or replacement data",
          arguments: ComposerDraftRace.allCases)
    private func mountedComposerDelayedDraftClear(scenario: ComposerDraftRace) async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .plan, rolesUseTools: false) {
            _, state, _, _, _, chat, foreign in
            let db = state.databaseBridge.db
            let connection = try #require(db.db)
            let root = try #require(state.selectedWorkspace?.path)
            let generation = try #require(db.startupReadReceipt)
            let scope = try db.readOrdinaryHistoryScope(sessionID: chat.id, expectedDirectory: root,
                expectedGeneration: generation)
            let owner = try db.captureComposerLaunchStorage(scope: scope, workspaceRoot: root,
                expectedGeneration: generation)
            let original = ChatDraftWriter.Snapshot(text: "A committed human draft", attachmentsJSON: "original opaque attachments")
            let newer = ChatDraftWriter.Snapshot(text: "A newer untouched draft", attachmentsJSON: "different attachments")
            let foreignDraft = ChatDraftWriter.Snapshot(text: "B untouched draft", attachmentsJSON: "foreign attachments")
            // An actual human commit precedes this conditional cleanup.
            let human = Message(role: .user, content: try #require(original.text))
            _ = try state.databaseBridge.commitNewQueuedHuman(human, scope: scope, composerOwner: owner)
            try #require(try db.setSessionDraft(sessionId: chat.id, text: original.text, attachmentsJSON: original.attachmentsJSON))
            try #require(try db.setSessionDraft(sessionId: foreign.id, text: foreignDraft.text,
                attachmentsJSON: foreignDraft.attachmentsJSON))
            let queue = DispatchQueue(label: "synthetic.composer.scoped-draft-clear")
            let writer = ChatDraftWriter(database: db, queue: queue)
            _ = try #require(writer.load(sessionID: chat.id)) // real dedup baseline
            queue.suspend()
            defer { queue.resume() }
            if scenario == .protectedLaterSameBytes {
                let storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
                let guideScope = try #require(ManualGuideChatPreviewScope(sessionID: chat.id,
                    projectID: root, projectRoot: root, sessionDirectory: root))
                let guideOwner = try #require(try db.captureManualGuideChatPreview(scope: guideScope,
                    expectedStorage: storage))
                try #require(writer.saveManualGuide(sessionID: chat.id, snapshot: original, owner: guideOwner))
            }
            writer.replaceCommittedComposerDraft(sessionID: chat.id, owner: owner,
                expected: [original], replacement: .init())
            switch scenario {
            case .unchanged: break
            case .sameIDReplacement:
                try connection.run("DELETE FROM main.sessions WHERE id=? COLLATE BINARY", chat.id)
                try db.insertSession(id: chat.id, projectId: root, title: "Replacement A", directory: root)
                // Even byte-identical inherited content must not be cleared.
                try #require(try db.setSessionDraft(sessionId: chat.id, text: original.text,
                    attachmentsJSON: original.attachmentsJSON))
                #expect(try !db.isComposerLaunchStorageCurrent(owner))
            case .newerPersisted:
                try #require(try db.setSessionDraft(sessionId: chat.id, text: newer.text,
                    attachmentsJSON: newer.attachmentsJSON))
            case .newerWriterEdit, .protectedLaterSameBytes:
                // Same bytes re-entered after admission are still newer input.
                // A protected pending Add must keep its original owner while
                // superseding cleanup, not enqueue an ownerless duplicate.
                writer.save(sessionID: chat.id, snapshot: original)
            case .ownerMutationDuringUpdate:
                try connection.run("""
                    CREATE TRIGGER composer_fixture_draft_owner_change AFTER UPDATE OF draft_text ON sessions
                    WHEN NEW.draft_text IS NULL BEGIN
                        UPDATE projects SET stable_id='synthetic-new-owner' WHERE id=NEW.project_id COLLATE BINARY;
                    END
                    """)
            }
            // Balance suspension even if a requirement throws before this point.
            queue.resume()
            queue.sync {}
            queue.suspend()
            let observed = try db.getSessionDraft(sessionId: chat.id)
            let wanted: ChatDraftWriter.Snapshot
            switch scenario {
            case .unchanged: wanted = .init()
            case .newerPersisted: wanted = newer
            default: wanted = original
            }
            #expect(observed.text == wanted.text && observed.attachmentsJSON == wanted.attachmentsJSON)
            #expect(writer.load(sessionID: chat.id) == wanted)
            let foreignStored = try db.getSessionDraft(sessionId: foreign.id)
            #expect(foreignStored.text == foreignDraft.text && foreignStored.attachmentsJSON == foreignDraft.attachmentsJSON)
            if scenario == .ownerMutationDuringUpdate {
                #expect(try db.isComposerLaunchStorageCurrent(owner), "Adversarial owner mutation and draft clear roll back together")
            }
            if scenario != .sameIDReplacement {
                #expect(try db.getMessagesBySession(sessionId: chat.id).filter { $0.role == "user" }.count == 1)
            }
        }
    }

    @Test("Actual mounted composer commit keeps a concurrently replaced durable draft despite attachment and text callbacks")
    private func mountedComposerDraftCallbackSuppression() async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .plan, rolesUseTools: false) {
            panel, state, _, _, _, chat, foreign in
            let db = state.databaseBridge.db
            let connection = try #require(db.db)
            let root = try #require(state.selectedWorkspace?.path)
            let writer = state.environment.drafts
            let barrierID = "synthetic-writer-barrier-" + UUID().uuidString
            try db.insertSession(id: barrierID, projectId: root, title: "Synthetic writer barrier", directory: root)
            state.modelRoutingConfiguration = .init(mode: .single)
            let text = "Original committed human with synthetic attachment"
            let image = ClipboardImage(base64: "AAAA", mimeType: "image/png")
            let original = ChatDraftWriter.makeSnapshot(text: text, images: [image], files: [])
            // The guarded offscreen probe mounts installed State but intentionally
            // replaces ordinaryBody with Color.clear. Run the exact production
            // draft lifecycle and callback here, not a fake session-ID assignment.
            panel.loadDraft(for: chat.id)
            for _ in 0..<100 {
                if panel.pendingDraftHydration == nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(panel.draftComposerSessionID == chat.id
                && panel.pendingDraftHydration == nil && panel.unresolvedDraftHydration == nil)
            let previousCallback = panel.attachmentStore.onChange
            defer { panel.attachmentStore.onChange = previousCallback }
            var attachmentCallbacks = 0
            panel.attachmentStore.onChange = {
                attachmentCallbacks += 1
                panel.saveDraftImmediately()
            }
            panel.messageText = text
            panel.attachmentStore.replaceImages([image])
            panel.saveDraftImmediately()
            // The real writer's API edit on a sacrificial third chat is its
            // serial-queue barrier, not a sleep or access to the live writer queue.
            _ = try await writer.replaceText(sessionID: barrierID, text: "before actual append")
            try #require(try db.setSessionDraft(sessionId: chat.id, text: original.text,
                attachmentsJSON: original.attachmentsJSON))
            try #require(try db.setSessionDraft(sessionId: foreign.id, text: "B remains", attachmentsJSON: "B attachments"))
            try connection.run("""
                CREATE TRIGGER composer_fixture_newer_draft AFTER INSERT ON messages
                WHEN NEW.role='user' BEGIN
                    UPDATE sessions SET draft_text='Newer A retained',
                        draft_attachments='{"v":1,"images":[],"files":[]}'
                    WHERE id=NEW.session_id COLLATE BINARY;
                END
                """)
            let scope = try #require(try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id))
            let activity = state.environment.workspaceActivity
            let phases = state.environment.turnPhases
            let token = try #require(activity.reserve(chat.id, for: phases))
            defer { activity.release(chat.id, token: token) }
            let draft = ComposerDraftSnapshot(text: text, files: [], images: [image])
            let receipt = try #require(ComposerLaunchReceipt(panel: panel, sessionID: chat.id, predecessor: scope,
                token: token, input: draft, originalDraft: draft))
            panel.pendingComposerLaunch = receipt
            try #require(receipt.claim(panel: panel, text: text, files: [], images: [image], sessionID: chat.id))
            let callbacksBeforeCommit = attachmentCallbacks
            let result = await panel.prepareDirectSendTurn(text: text, files: [], images: [image], agentModeOverride: nil,
                retryPlan: nil, existingUserMessageID: nil, explicitSessionID: chat.id,
                capturedPredecessor: scope, composerLaunch: receipt)
            try #require(result != nil && receipt.committed)
            #expect(panel.messageText.isEmpty && panel.attachmentStore.attachedImages.isEmpty)
            #expect(attachmentCallbacks > callbacksBeforeCommit)
            // Exercise the actual text callback path after the synchronous
            // attachment callback, then drain all resulting real GCD writes.
            panel.saveDraftImmediately()
            _ = try await writer.replaceText(sessionID: barrierID, text: "after actual append")
            let stored = try db.getSessionDraft(sessionId: chat.id)
            #expect(stored.text == "Newer A retained" && stored.attachmentsJSON == #"{"v":1,"images":[],"files":[]}"#)
            let foreignStored = try db.getSessionDraft(sessionId: foreign.id)
            #expect(foreignStored.text == "B remains" && foreignStored.attachmentsJSON == "B attachments")
            #expect(try db.getMessagesBySession(sessionId: chat.id).filter { $0.role == "user" }.map(\.content) == [text])
            #expect(try db.getMessagesBySession(sessionId: foreign.id).isEmpty)
            #expect(phases.turn(for: chat.id) == nil)
        }
    }
}
#endif
