import Foundation
import SQLite
import Synchronization
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderServices

@MainActor
@Suite("Exact benign local reference lookup", .serialized)
struct ReviewedLocalReferenceLookupTests {
    private typealias Projection = PointSkillRecommendationProjection
    private let prompt = "Check the wrapping of two synthetic ordinary labels."
    private let text = "При ширинах 280 и 620 pt отдельно сравниваются буквальный текст, высота длинной строки и восстановление геометрии. Измерение высоты не доказывает каждый глиф или совместимость с другой ОС."
    private let time = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("Real authored local guide and exact separately approved editorial note produce scoped passive facts")
    func exactCurrentLookup() throws {
        let db = DatabaseManager.createInMemory()
        let fixture = try seed(db, withNote: true)
        let owner = try makeOwner(db, revision: fixture.revision)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only=ON")
        let writes = sql.totalChanges
        let trace = Mutex<[String]>([])
        sql.trace { value in trace.withLock { $0.append(value) } }
        defer { sql.trace(nil) }
        let result = try #require(try ReviewedLocalReferenceLookup.lookup(prompt: prompt,
            captured: owner, database: db, current: { owner }))
        let selection = try #require(result.recommendations.first(where: { $0.disposition == .locallySelected }))
        #expect(selection.edition.editionID == fixture.target.editionID)
        #expect(selection.edition.guideID == fixture.target.guideID)
        #expect(selection.edition.sourceRevision == fixture.target.sourceRevision)
        #expect(selection.referenceNote?.noteID == fixture.noteID)
        #expect(selection.referenceNote?.text.utf8.elementsEqual(text.utf8) == true)
        #expect(selection.referenceNote?.noteSHA256 == Projection.digest(text))
        #expect(result.projectedReferenceBytes == text.utf8.count && sql.totalChanges == writes)
        let statements = trace.withLock { $0.joined(separator: "\n").lowercased() }
        #expect(statements.contains("versioned_skill_search match"))
        #expect(statements.contains("n.note_utf8"))
        #expect(!statements.contains("markdown_utf8"))
        #expect(result.owner == owner)
    }

    @Test("Unknown, changed, ordinary and stale visits never read catalogue data")
    func refuseBeforeRead() throws {
        let db = DatabaseManager.createInMemory()
        let fixture = try seed(db, withNote: true)
        let owner = try makeOwner(db, revision: fixture.revision)
        let stale = try makeOwner(db, revision: fixture.revision)
        let otherPrompt = "Review the structure of a local static HTML fixture."
        let other = try makeOwner(db, revision: fixture.revision, prompt: otherPrompt)
        let sql = try #require(db.db)
        let trace = Mutex<[String]>([])
        sql.trace { value in trace.withLock { $0.append(value) } }
        defer { sql.trace(nil) }
        for changed in [prompt + " Also do something else.", prompt + "\n", otherPrompt] {
            #expect(try ReviewedLocalReferenceLookup.lookup(prompt: changed, captured: owner,
                database: db, current: { owner }) == nil)
        }
        #expect(try ReviewedLocalReferenceLookup.lookup(prompt: prompt, captured: owner,
            database: db, current: { stale }) == nil)
        #expect(try ReviewedLocalReferenceLookup.lookup(prompt: otherPrompt, captured: owner,
            database: db, current: { other }) == nil)
        #expect(ReviewedLocalReferenceTopic.match(prompt, mode: .normal) == nil)
        #expect(trace.withLock { $0.isEmpty })
    }

    @Test("Explicit edition exclusion and missing independent note do not expose note text")
    func exclusionAndMissingNote() throws {
        let db = DatabaseManager.createInMemory()
        let fixture = try seed(db, withNote: true)
        let owner = try makeOwner(db, revision: fixture.revision, mode: .orchestrator)
        let query = try #require(ReviewedLocalReferenceTopic.syntheticLabelWrapping.query)
        let page = try #require(try db.searchVersionedSkills(query, expectedGeneration: owner.generation))
        let hit = try #require(page.hits.first { $0.editionID == fixture.target.editionID })
        let edition = try #require(Projection.Edition(hit: hit))
        let sql = try #require(db.db)
        let trace = Mutex<[String]>([])
        sql.trace { value in trace.withLock { $0.append(value) } }
        let excluded = try #require(try ReviewedLocalReferenceLookup.lookup(prompt: prompt, captured: owner,
            database: db, current: { owner }, exclusions: .init(owner: owner, editions: [edition])))
        #expect(excluded.recommendations.first(where: { $0.edition == edition })?.disposition == .excludedByUser)
        #expect(excluded.projectedReferenceBytes == 0)
        #expect(!trace.withLock { $0.joined(separator: "\n").contains("n.note_utf8") })
        sql.trace(nil)
        let withdrawn = try db.setReviewedSkillReferenceHead(target: fixture.target,
            expectedCurrentNoteID: fixture.noteID, selectedNoteID: nil, expectedGeneration: owner.generation,
            expectedCatalogRevision: fixture.revision)
        #expect(try ReviewedLocalReferenceLookup.lookup(prompt: prompt, captured: owner,
            database: db, current: { owner }) == nil)
        let fresh = try makeOwner(db, revision: withdrawn)
        let absent = try #require(try ReviewedLocalReferenceLookup.lookup(prompt: prompt, captured: fresh,
            database: db, current: { fresh }))
        #expect(absent.recommendations.first(where: { $0.edition == edition })?.disposition == .metadataOnly)
        #expect(absent.projectedReferenceBytes == 0 && absent.recommendations.compactMap(\.referenceNote).isEmpty)
    }

    @Test("A visit superseded after the metadata page is read cannot read a note")
    func retiredBeforeNoteRead() throws {
        let db = DatabaseManager.createInMemory()
        let fixture = try seed(db, withNote: true)
        let owner = try makeOwner(db, revision: fixture.revision)
        let other = try makeOwner(db, revision: fixture.revision)
        let sql = try #require(db.db)
        let trace = Mutex<[String]>([])
        sql.trace { value in trace.withLock { $0.append(value) } }
        defer { sql.trace(nil) }
        let result = try ReviewedLocalReferenceLookup.lookup(prompt: prompt, captured: owner, database: db,
            current: {
                trace.withLock { entries in
                    entries.contains(where: { $0.lowercased().contains("versioned_skill_search match") })
                        ? other : owner
                }
            })
        #expect(result == nil)
        let statements = trace.withLock { $0.joined(separator: "\n").lowercased() }
        #expect(statements.contains("versioned_skill_search match"))
        #expect(!statements.contains("n.note_utf8"))
    }

    @Test("A different separately stored note cannot inherit the exact reviewed seed approval")
    func replacedNoteStaysMetadataOnly() throws {
        let db = DatabaseManager.createInMemory()
        let fixture = try seed(db, withNote: true)
        let generation = try #require(db.startupReadReceipt)
        let alternative = "A distinct local editorial description, not the selected seed."
        let proposed = VersionedSkillReferenceNoteInput(target: fixture.target, editorialID: UUID(),
            editorialSource: "myCoder synthetic editorial fixture", reviewerDeclared: "Synthetic fixture reviewer",
            reviewedAt: time, text: alternative, noteSHA256: Projection.digest(alternative), head: .keep)
        let stored = try db.importReviewedOwnSkillReferenceNotes([proposed], expectedGeneration: generation,
            expectedCatalogRevision: fixture.revision)
        let noteID = try #require(stored.notes.first?.noteID)
        let next = try db.setReviewedSkillReferenceHead(target: fixture.target, expectedCurrentNoteID: fixture.noteID,
            selectedNoteID: noteID, expectedGeneration: generation, expectedCatalogRevision: stored.catalogRevision)
        let owner = try makeOwner(db, revision: next)
        let result = try #require(try ReviewedLocalReferenceLookup.lookup(prompt: prompt,
            captured: owner, database: db, current: { owner }))
        #expect(result.recommendations.first?.disposition == .metadataOnly)
        #expect(result.projectedReferenceBytes == 0 && result.recommendations.compactMap(\.referenceNote).isEmpty)
    }

    @Test("Only the exact proposed benign appendix changes the final user element in the existing local wire encoder")
    func boundedPreparedDataPreview() throws {
        let db = DatabaseManager.createInMemory()
        let fixture = try seed(db, withNote: true)
        let owner = try makeOwner(db, revision: fixture.revision)
        let result = try #require(try ReviewedLocalReferenceLookup.lookup(prompt: prompt, captured: owner,
            database: db, current: { owner }))
        let system = "Existing fixture system text"
        let old = "## История чата\nExact previously assembled data.\n\n## Запрос\n" + prompt
        let pack = CompiledContextPack(sections: [
            .init(title: "История чата", body: "Exact previously assembled data."),
            .init(title: "Запрос", body: prompt)], citations: [], unknowns: [],
            manifest: .init(included: [], dropped: [], considered: 0), estimatedTokens: 32,
            text: old, memoryIDs: [], ledgerSummary: nil, planStatus: nil, systemPrompt: system)
        let base = SendContextPreparation(modelText: old, pack: pack, status: .compiled)
        let prior: [ChatHistoryBuilder.Turn] = [
            .init(role: "user", content: "  Original prior string \u{0065}\u{0301}.", isFinished: true),
            .init(role: "assistant", content: "Original prior response", isFinished: true)
        ]
        let prepared = try #require(ReviewedLocalReferenceSupplement.propose(prompt: prompt, base: base,
            system: system, prior: prior, fullWindowTokens: 4_096, attachmentCount: 0, result: result, current: owner))
        #expect(Data(prepared.userText.utf8).starts(with: Data(old.utf8)))
        #expect(prepared.userText.hasSuffix(text) && prepared.editorialNoteSHA256 == Projection.digest(text))
        #expect(prepared.baseUserTextSHA256 == Projection.digest(old))
        #expect(prepared.preparedUserTextSHA256 == Projection.digest(prepared.userText) && !prepared.compatibilityVerified)
        let baselineMessages = ChatHistoryBuilder.messages(systemPrompt: system, priorTurns: prior, userText: old)
        let previewMessages = ChatHistoryBuilder.messages(systemPrompt: system, priorTurns: prior, userText: prepared.userText)
        let baseline = try DirectChatClient.requestBody(model: "synthetic-local-fixture", messages: baselineMessages).encoded()
        let assembled = try DirectChatClient.requestBody(model: "synthetic-local-fixture", messages: previewMessages).encoded()
        let baseJSON = try JSONValue.decode(baseline)
        let previewJSON = try JSONValue.decode(assembled)
        let oldRows = try #require(baseJSON["messages"]?.arrayValue)
        let newRows = try #require(previewJSON["messages"]?.arrayValue)
        #expect(oldRows.count == newRows.count && Array(oldRows.dropLast()) == Array(newRows.dropLast()))
        #expect(oldRows.last?["role"]?.stringValue == "user" && newRows.last?["role"]?.stringValue == "user")
        #expect(newRows.last?["content"]?.stringValue?.utf8.elementsEqual(prepared.userText.utf8) == true)
        #expect(baseJSON["model"] == previewJSON["model"] && baseJSON["stream"] == previewJSON["stream"])
        #expect(base.modelText.utf8.elementsEqual(old.utf8) && base.pack == pack)
        // Local encoder only: no actual HTTP, provider, tool, or claim of a cache hit.
        #expect(ReviewedLocalReferenceSupplement.propose(prompt: prompt, base: base, system: system, prior: prior,
            fullWindowTokens: 24, attachmentCount: 0, result: result, current: owner) == nil)
        #expect(ReviewedLocalReferenceSupplement.propose(prompt: prompt, base: base, system: system, prior: prior,
            fullWindowTokens: 4_096, attachmentCount: 1, result: result, current: owner) == nil)
        #expect(ReviewedLocalReferenceSupplement.propose(prompt: prompt, base: base, system: system + " changed", prior: prior,
            fullWindowTokens: 4_096, attachmentCount: 0, result: result, current: owner) == nil)
        #expect(ReviewedLocalReferenceSupplement.propose(prompt: prompt, base: base, system: system, prior: prior,
            fullWindowTokens: 4_096, attachmentCount: 0, result: result, current: nil) == nil)
    }

    private func seed(_ db: DatabaseManager, withNote: Bool) throws
        -> (target: VersionedSkillReferenceTarget, revision: Int64, noteID: Int64?) {
        let seed = try VersionedManualSkillSeed.bundledEditions()
        let index = try #require(seed.firstIndex { $0.guideID == "manual-swiftui-macos-line-wrapping" })
        let exact = seed[index]
        let generation = try #require(db.startupReadReceipt)
        let rows = try db.importReviewedSkillEditions(seed, expectedGeneration: generation)
        try #require(rows.count == seed.count)
        let row = rows[index]
        guard case .reviewedBody(_, let digest) = exact.content else { throw FixtureError.missingBody }
        let target = VersionedSkillReferenceTarget(editionID: row.editionID, guideID: exact.guideID,
            versionLabel: exact.versionLabel, sourceOrigin: exact.sourceOrigin, sourceLocator: exact.sourceLocator,
            sourceRevision: exact.sourceRevision, bodySHA256: digest)
        let revision = try #require(try db.readCurrentVersionedSkillCatalogRevision(expectedGeneration: generation))
        guard withNote else { return (target, revision, nil) }
        let imported = try VersionedManualSkillReferenceSeed.importBundledNotes(database: db,
            expectedGeneration: generation, expectedCatalogRevision: revision)
        return (target, imported.catalogRevision,
                imported.notes.first(where: { $0.target == target })?.noteID)
    }

    @Test("An actual task phrase selects its current edition, no other content, and obeys the user's exclusion")
    func requestSelection() throws {
        let db = DatabaseManager.createInMemory()
        let fixture = try seed(db, withNote: true)
        let cases = [
            ("Check SwiftUI wrapping of long labels on macOS.", "manual-swiftui-macos-line-wrapping"),
            ("Проверь структуру статического HTML.", "manual-static-html-source-reading"),
            ("Check PWA rendering after JavaScript.", "manual-pwa-render-planning"),
            ("Review the glTF export.", "manual-3d-model-workflow"),
            ("Review 3D animation timing.", "manual-3d-video-workflow"),
            ("Проверь архитектуру модулей SwiftPM.", "manual-swift-architecture-planning"),
            ("Review Rust modules.", "manual-rust-architecture-planning"),
            ("Review React component architecture.", "manual-react-architecture-planning")
        ]
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only=ON")
        let writes = sql.totalChanges
        for (index, pair) in cases.enumerated() {
            let (prompt, id) = pair
            let mode: ContextMode = index.isMultiple(of: 2) ? .pointContext : .orchestrator
            let owner = try makeOwner(db, revision: fixture.revision, prompt: prompt, mode: mode)
            let pack = CompiledContextPack(sections: [.init(title: "Запрос", body: prompt)],
                citations: [], unknowns: [], manifest: .init(included: [], dropped: [], considered: 0),
                estimatedTokens: 10, text: prompt, memoryIDs: [], ledgerSummary: nil, planStatus: nil, systemPrompt: "sys")
            var base = SendContextPreparation(modelText: prompt, pack: pack, status: .noEvidence)
            base.onlyCurrentRequest = true
            let selected = try PointGuidePreparation.prepare(prompt: prompt, base: base, system: "sys",
                limit: 8192, database: db, owner: owner, includeNote: true, current: { owner })
            let guide = try #require(selected.guides.first, "Missing \(id)")
            #expect(guide.id == id && guide.status == .included)
            #expect(guide.preparedTextSHA256 == Projection.digest(selected.text))
            let note = try #require(guide.note)
            #expect(selected.text.hasSuffix(note))
            let excluded = try PointGuidePreparation.prepare(prompt: prompt, base: base, system: "sys",
                limit: 8192, database: db, owner: owner, includeNote: false, current: { owner })
            #expect(excluded.text == prompt && excluded.guides.first?.status == .excluded)
            #expect(excluded.guides.first?.note == nil)
            let stale = try PointGuidePreparation.prepare(prompt: prompt, base: base, system: "sys",
                limit: 8192, database: db, owner: owner, includeNote: true, current: { nil })
            #expect(stale.guides.isEmpty && stale.text == prompt)
        }
        #expect(sql.totalChanges == writes)
        for unsafe in ["SwiftUI", "run shell and wrap SwiftUI labels", "SwiftUI labels wrap\npassword=TEST",
                       "Review Rust modules and React components."] {
            #expect(ReviewedLocalReferenceTopic.match(unsafe, mode: .pointContext) == nil)
        }
    }

    private enum FixtureError: Error { case missingBody }

    private func makeOwner(_ db: DatabaseManager, revision: Int64, prompt: String? = nil,
                           mode: ContextMode = .pointContext) throws -> Projection.Owner {
        let generation = try #require(db.startupReadReceipt)
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: "fixture-chat",
            projectRoot: "/synthetic-reference", workspaceRoot: "/synthetic-reference"))
        let actual = prompt ?? self.prompt
        let snapshot = PointRequestSnapshot(requestID: "fixture-request", userID: "fixture-user",
            assistantID: "fixture-answer", mode: mode, recordedAt: time, sessionID: scope.sessionID,
            projectRoot: scope.projectRoot, prompt: actual, materials: [], sources: [], omitted: 0)
        return try #require(Projection.Owner(snapshot: snapshot, scope: scope, userID: snapshot.userID, prompt: actual,
            observation: .init(mode: mode, enteredPointCollection: true, observedAt: time),
            taskScope: .reviewedBenignDevelopment, generation: generation, sceneID: UUID(), selectionVisit: UUID(),
            feedVisit: UUID(), bridgeIdentity: ObjectIdentifier(db), catalogRevision: revision,
            catalogPresentationRevision: UUID()))
    }
}
