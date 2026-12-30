#if DEBUG
import Foundation
import SQLite3
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

extension NativeMountedTaskGuidanceComposerTests {
    /// The fixture is an actual registered project with an observed Swift
    /// manifest and an inert same-topic, wrong-stack decoy. No user profile.
    func seedOrdinaryMetadataFixture(state: AppState) throws {
        let db = state.databaseBridge.db
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let project = try #require(state.selectedWorkspace)
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let manifest = root.appendingPathComponent("Package.swift")
        let bytes = Data("// swift-tools-version: 6.0\nimport PackageDescription\n".utf8)
        try bytes.write(to: manifest)
        let records = [FileIndexRecord(path: "Package.swift", hash: VersionedSkillCatalogIdentity.digest(bytes),
            size: bytes.count, lastModified: 0, language: "swift", searchableText: "SYNTHETIC_INDEX_BODY_DO_NOT_READ")]
        ProjectFileIndexStore.save(projectPath: project.path, records: records, database: db)
        let verified = ProjectStackMetadataEvidence.observe(projectRoot: project.path, records: records,
            prompt: "Fix Swift cursor pagination")
        #expect(verified?.verifiedStack == "Swift")
        let generation = try #require(db.startupReadReceipt)
        for (id, stack, marker) in [("swift-cursor-live", "Swift", "SYNTHETIC_UNTRUSTED_SWIFT_BODY"),
                                    ("rust-cursor-decoy", "Rust", "SYNTHETIC_UNTRUSTED_RUST_BODY")] {
            let opaque = Data(marker.utf8)
            _ = try db.importReviewedSkillEditions([.init(guideID: id, versionLabel: "v1",
                sourceOrigin: "github:synthetic/ordinary-metadata", sourceLocator: id + ".md",
                sourceRevision: "fixture-r1", licenseID: "MIT", licenseNotice: "Synthetic notice",
                name: "Cursor pagination", summary: "Cursor pagination", category: "synthetic",
                tags: ["Cursor pagination"], stack: [stack], declaredRequirements: nil,
                content: .reviewedBody(markdownUTF8: opaque, expectedSHA256: VersionedSkillCatalogIdentity.digest(opaque)),
                head: .ifAbsent)], expectedGeneration: generation)
        }
    }

    /// Actual composer, H05 projection and report host; no engine terminal or
    /// real provider is claimed. The HTTP body is physically intercepted.
    func verifyOrdinaryMetadataDispatch(panel: ChatPanelView, state: AppState, store: MessageStore,
                                        chat: ChatSession) async throws {
        let prompt = "Fix Swift cursor pagination"
        let database = state.databaseBridge.db
        let archive = state.environment.promptArchive
        try #require(database.isInMemory && archive.hasExplicitDatabaseOwner(database))
        archive.preloadIfNeeded()
        try #require(archive.isReady)
        let rawPredecessor = try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id)
        let predecessor = try #require(rawPredecessor)
        let originalCapture = try #require(panel.captureComposerTaskGuidance(predecessor: predecessor,
            prompt: prompt, files: [], images: []))
        #expect(originalCapture.pending.scope.verifiedStackLabel == "Swift")
        #expect(originalCapture.pending.scope.stackEvidence != nil)
        let casual = try #require(panel.captureComposerTaskGuidance(predecessor: predecessor,
            prompt: "Hello, let's chat", files: [], images: []))
        #expect(casual.pending.scope.verifiedStack == nil)
        let manifest = URL(fileURLWithPath: predecessor.owner.storedDirectory).appendingPathComponent("Package.swift")
        try Data("// swift-tools-version: 6.1\nimport PackageDescription\n".utf8).write(to: manifest)
        let refreshed = try #require(panel.composerTaskGuidanceScope(predecessor: predecessor,
            taskID: originalCapture.pending.scope.owner.taskID, prompt: prompt))
        #expect(refreshed.verifiedStackLabel == "Swift")
        #expect(refreshed.stackEvidence != originalCapture.pending.scope.stackEvidence)
        #expect(!originalCapture.pending.matchesBeforeAdmission(scope: refreshed, userID: originalCapture.userID, prompt: prompt))
        let capture = try #require(panel.captureComposerTaskGuidance(predecessor: predecessor,
            prompt: prompt, files: [], images: []))
        #expect(capture.pending.scope.stackEvidence == refreshed.stackEvidence)
        let handoff = ComposerTurnHandoff(text: prompt, files: [], images: [], sessionID: chat.id,
            includeGuide: nil, taskGuidance: capture)
        var actual: DirectSendPreparationResult?
        let delivered = await handoff.deliver { payload in
            actual = await panel.prepareDirectSendTurn(text: payload.text, files: payload.files, images: payload.images,
                agentModeOverride: nil, retryPlan: nil, existingUserMessageID: nil, explicitSessionID: payload.sessionID,
                capturedPredecessor: predecessor, composerGuidance: payload.taskGuidance)
        }
        try #require(delivered)
        let prepared = try #require(actual)
        let primary = try #require(prepared.capturedRoute.primary)
        let session = try #require(prepared.sendSessionID)
        let human = try #require(prepared.appendedUserMessageID)
        let (instruction, pinnedReference) = try verifiedArchiveInstruction(prepared: prepared, prompt: prompt,
            state: state, archive: archive)
        let context = SendContextPreparationLogic.prepare(message: prompt, records: [], projectPath: prepared.capturedProjectRoot,
            isEnabled: false)
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let baseReport = ContextAssemblyReport(entries: [.init(key: "fixture", title: "Prepared system", request: "",
            processing: "", result: "Original local report", status: .done, durationMilliseconds: nil)],
            summary: "Original fixture")
        let host = try #require(panel.makeOrdinaryTaskGuidanceHost(prepared: prepared, prompt: prompt,
            preparation: context, instruction: instruction, initialPlainComposer: true,
            capturedDate: Date(timeIntervalSince1970: 0), timeZone: utc, finishReport: { _, _ in baseReport }))
        store.update(id: human, in: session) { row in
            row.parts = MessagePartsBuilder.displayParts(text: prompt, images: [])
                + SendContextPreparationLogic.contextParts(context)
            row.contextSummary = SendContextPreparationLogic.summary(context)
            row.sendInfo = prepared.earlySendInfo
        }
        let phases = state.environment.turnPhases
        let turn = state.beginGeneration(sessionID: session, assistantID: prepared.assistantID, awaitingDispatch: true)
        defer { _ = state.endGeneration(turn, phase: .cancelled) }
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        guard case .ordinary(let admission) = prepared.directHistoryAdmission(rawText: prompt, warning: nil) else {
            Issue.record("Expected real ordinary history admission")
            return
        }
        let schemas = instruction.contract.nativeTools(supported: ProviderCapabilityGates.canUseTools(
            modelID: primary.model, providerID: primary.providerID,
            providers: state.serverProviders, customProviders: state.customProviders))
        let directParts = MessagePartsBuilder.build(text: context.modelText, files: [], images: [])
            .compactMap(\.openAICompatible)
        let bound = try await OrdinaryDirectHistorySendService.prepare(admission, turn: turn,
            modelText: context.modelText, directParts: directParts, system: instruction.text,
            dialect: schemas == nil ? .text : .native, bridge: state.databaseBridge, store: store, phases: phases,
            expectedScope: predecessor, resolveGuidance: { snapshot in
                try host.resolve(panel: panel, primary: primary, snapshot: snapshot, turn: turn, phases: phases,
                                 instruction: instruction, nativeTools: schemas)
            })
        defer { store.unbindOrdinaryWirePresentation(bound.binding) }
        let final = try #require(bound.taskGuidance)
        #expect(final.bound.pending.scope.stackEvidence == capture.pending.scope.stackEvidence)
        #expect(final.guidance.recommendation.catalogHint?.verifiedStack == "Swift")
        #expect(final.instruction.blocks.filter { $0.title == "project-legacy-Reference guidance" }.map(\.text)
            == [pinnedReference])
        #expect(bound.systemPrompt.components(separatedBy: pinnedReference).count == 2)
        let original = bound.messages.map { $0.openAIWireJSON() }
        let report = try await captureOwnedMetadataReport(host: host, final: final, bound: bound, panel: panel,
            primary: primary, phases: phases, database: database)
        let entry = try #require(report.entries.first { $0.key == "ordinary-local-guide-metadata" })
        let exactDigest = VersionedSkillCatalogIdentity.digest(Data("SYNTHETIC_UNTRUSTED_SWIFT_BODY".utf8))
        #expect(entry.title == "Prepared local guide suggestions")
        #expect(entry.processing == "Metadata only; not sent to the model")
        #expect(entry.request == "Swift" && entry.result.contains("swift-cursor-live@v1") && entry.result.contains(exactDigest))
        #expect(entry.result.contains("github:synthetic/ordinary-metadata/swift-cursor-live.md"))
        #expect(entry.result.contains("cursor, pagination") && !entry.result.contains("rust-cursor-decoy"))
        #expect(report.entries.first == baseReport.entries.first)
        #expect(bound.messages.map { $0.openAIWireJSON() } == original && final.advertisedNativeTools == schemas)
        let before = try #require(store.messages(in: session).first { $0.id == prepared.assistantID })
        #expect(!before.parts.contains { if case .contextAssembly = $0 { return true }; return false })
        let fence = OrdinaryTaskGuidanceDispatchFence()
        var didPublish = false
        try await MountedGuidancePhysicalEvidence.acceptedOrdinaryMetadata(target: primary, messages: bound.messages,
            tools: schemas, system: bound.systemPrompt, rawPrompt: prompt,
            excluded: ["swift-cursor-live", "rust-cursor-decoy", "SYNTHETIC_UNTRUSTED_SWIFT_BODY",
                "SYNTHETIC_UNTRUSTED_RUST_BODY", "SYNTHETIC_INDEX_BODY_DO_NOT_READ", exactDigest],
            defaults: state.defaults, authorize: { target in
                let local = LocalProviderLogic.load(defaults: state.defaults)
                try DirectRequestDispatch.validate(primary, custom: state.customProviders, local: local)
                try DirectRequestDispatch.validate(target, custom: state.customProviders, local: local)
                try bound.admitDispatch(store: store, phases: phases)
                try fence.authorize(host, panel: panel, primary: primary, target: target)
            }, requestStarted: {
                // Same scoped update sequence as DirectOpenAI's actual local report handler.
                fence.observeRequestStarted(turn: turn, phases: phases, prepared: bound, store: store)
                didPublish = store.updateLiveAssistantReply(for: turn, phases: phases) { row in
                    MessageResponseMergeLogic.upsertContextAssemblyPart(&row.parts, report: report)
                }
            })
        #expect(didPublish)
        let displayed = try #require(store.messages(in: session).first { $0.id == prepared.assistantID })
        let localReport = displayed.parts.compactMap { part -> ContextAssemblyReport? in
            if case .contextAssembly(let report) = part { return report }
            return nil
        }
        #expect(localReport == [report])
    }

    /// - Input: actual prepared ordinary host and its explicitly owned synthetic workspace archive.
    /// - Output: production turnInstruction plus the independently pinned reviewed reference block.
    /// - What: prove actual automatic selection, reviewed edition and exact scoped block; archive cannot add tools.
    /// - Dependencies: bundled reviewed snapshot, live owned archive selection and actual host contract.
    private func verifiedArchiveInstruction(prepared: DirectSendPreparationResult, prompt: String, state: AppState,
        archive: PromptArchiveService) throws -> (TurnDelivery.Instruction, String) {
        let bindings = prepared.capturedMCPBindingsForDirectTurn([])
        let instruction = ChatPanelView.turnInstruction(route: prepared.capturedRoute.route, userRules: "",
            toolRoot: prepared.capturedToolRoot, isProject: true, agentMode: prepared.agentMode, message: prompt,
            localPlan: nil, priorTurns: prepared.priorTurnsForContext, archive: archive, contextLimitTokens: 32_768,
            contextMode: .normal, homeDirectory: state.registryHomeDirectory, capturedMCPBindings: bindings)
        let without = TurnDelivery.build(route: prepared.capturedRoute.route, userRules: "",
            projectRoot: prepared.capturedToolRoot, isProject: true, agentMode: prepared.agentMode,
            contextLimitTokens: 32_768, homeDirectory: state.registryHomeDirectory, message: prompt,
            archive: .disabled, contextMode: .normal, capturedMCPBindings: bindings)
        #expect(instruction.contract.names == without.contract.names)
        #expect(instruction.contract.nativeTools(supported: true) == without.contract.nativeTools(supported: true))
        #expect(!without.blocks.contains { $0.title == "Reference guidance" })
        let bundle = try PromptArchiveBundle.load()
        let pin = try #require(bundle.fragments.first { $0.id == "system-prompt-doing-tasks-security" })
        let selection = try #require(archive.selection(decision: instruction.decision, message: prompt,
            isContinuation: false, isGoalTurn: false, plannerPicks: []))
        try #require(PromptArchiveReview.isAllowed(id: pin.id, fragment: pin))
        #expect(selection.fragments.count <= PromptArchiveSelector.maxFragments)
        #expect(selection.fragments.allSatisfy { fragment in
            PromptArchiveReview.isAllowed(id: fragment.id, fragment: fragment)
        })
        let selectedPin = try #require(selection.fragments.first { $0.id == pin.id })
        #expect(selectedPin.ccVersion == pin.ccVersion && selectedPin.body.utf8.elementsEqual(pin.body.utf8))
        let scoped = try #require(instruction.contract.consistentBlocks([
            .init(title: "Reference guidance", text: PromptArchiveSelector.render(selection))
        ]).first)
        try #require(!scoped.text.isEmpty && scoped.text.contains(pin.id))
        #expect(instruction.blocks.filter { $0.title == "Reference guidance" } == [scoped])
        return (instruction, scoped.text)
    }

    /// Deny imported/notes/index-body reads and any writes throughout the
    /// actual mounted ordinary metadata host's asynchronous preparation.
    private func captureOwnedMetadataReport(host: OrdinaryTaskGuidanceHostInput, final: TaskGuidanceFinalComposition.Prepared,
        bound: PreparedOrdinaryDirectHistory, panel: ChatPanelView, primary: RotationTarget,
        phases: TurnPhaseCenter, database: DatabaseManager) async throws -> ContextAssemblyReport {
        let sql = try #require(database.db)
        let authorizer = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            guard action == SQLITE_READ, let table else { return SQLITE_OK }
            let name = String(cString: table), field = column.map { String(cString: $0) }
            if name == "versioned_skill_body" && field == "markdown_utf8" { return SQLITE_DENY }
            if ["personal_skill_note", "versioned_skill_reference_note", "versioned_skill_reference_head"].contains(name) {
                return SQLITE_DENY
            }
            if name.hasSuffix("_file_index") && field == "text" { return SQLITE_DENY }
            return SQLITE_OK
        }, nil)
        try #require(authorizer == SQLITE_OK)
        defer {
            _ = sqlite3_set_authorizer(sql.handle, nil, nil)
            do { try sql.execute("PRAGMA query_only=OFF") }
            catch { Issue.record("Could not end synthetic query-only fixture") }
        }
        try sql.execute("PRAGMA query_only=ON")
        let before = sql.totalChanges
        let result = await host.finishReportWithOwnedMetadata(final: final, complete: bound,
            panel: panel, primary: primary, phases: phases)
        #expect(sql.totalChanges == before)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        return try #require(result)
    }
}
#endif
