import Testing
import Foundation
import MyCoderCore
import MyCoderStorage
import MyCoderServices

@Suite("One user request per point-context shift")
struct PointRequestIsolationTests {
    private let root = "/tmp/point-request-fixture"

    private func example(_ session: String, _ prompt: String, id: String, mode: ContextMode = .pointContext)
        -> PointRequestSnapshot {
        PointRequestSnapshot(requestID: id, userID: "u" + id, assistantID: "a" + id, mode: mode,
                             recordedAt: Date(), sessionID: session, projectRoot: root,
                             prompt: prompt, materials: [], sources: [], omitted: 0)
    }

    @Test("Standalone request notes persist but cannot grant a file scope or inherit another workspace")
    func standalone() async throws {
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db)
        let generation = try #require(db.startupReadReceipt)
        let key = ChatSession.standaloneProjectKey
        let a = try #require(PointTaskScope(sessionID: "A", projectRoot: key, workspaceRoot: nil))
        #expect(a.files == nil)
        #expect(PointTaskScope(sessionID: "A", projectRoot: key, workspaceRoot: root) == nil)
        bridge.createSession(id: "A", projectId: key, title: "A", directory: key)
        var info = MessageSendInfo(modelID: "loopback", sentAt: Date())
        let snap = PointRequestSnapshot(requestID: "r", userID: "u", assistantID: "a", mode: .pointContext,
            recordedAt: Date(), sessionID: "A", projectRoot: "", prompt: "Report", materials: [], sources: [], omitted: 0)
        info.pointRequest = snap
        let row = Message(id: "u", role: .user, content: "Report", isFinished: true, sendInfo: info)
        try #require(bridge.saveMessageReportingFailure(row, sessionId: "A"))
        try db.addPointNote(scope: a, generation: generation, requestID: "r", kind: .decision, detail: "Approved title")
        let details = try #require(try db.pointTaskDetails(scope: a, generation: generation, snapshot: snap))
        #expect(details.files == nil)
        let ledger = PointMaterialPreparation.ledger(session: "A", root: "", goal: nil,
                                                    sources: PointTaskReview.activeSources(details.events))
        let prepared = SendContextPreparationLogic.prepare(message: "Continue", records: [],
                                                          projectPath: "", isEnabled: true, ledger: ledger)
        let result = await PointMaterialPreparation.prepare(prepared, previous: [])
        #expect(result.preparation.onlyCurrentRequest)
        #expect(result.preparation.modelText.contains("Approved title"))
        #expect(!result.preparation.modelText.contains("Report"))
    }

    @Test("Independent human observations persist outside transcript and are keyed before ranking")
    func evidence() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db)
        let a = try #require(PointTaskScope(sessionID: "A", projectRoot: root, workspaceRoot: root))
        let b = try #require(PointTaskScope(sessionID: "B", projectRoot: root, workspaceRoot: root))
        for session in ["A", "B"] {
            bridge.createSession(id: session, projectId: root, title: session, directory: root)
        }
        for (session, prompt, id) in [("A", "Change labels", "1"), ("B", "Foreign marker", "2"), ("A", "Check again", "3")] {
            var info = MessageSendInfo(modelID: "loopback", sentAt: Date())
            info.pointRequest = example(session, prompt, id: id)
            let row = Message(id: "u"+id, role: .user, content: prompt, isFinished: true, sendInfo: info)
            for _ in 0..<2 { try #require(bridge.saveMessageReportingFailure(row, sessionId: session)) }
            let answer = Message(id: "a"+id, role: .assistant, content: "Everything passed", isFinished: true)
            try #require(bridge.saveMessageReportingFailure(answer, sessionId: session))
        }
        let first = try #require(try db.pointEvents(scope: a, generation: generation))
        #expect(first.map(\.requestID) == ["1","1","3","3"])
        #expect(first.map(\.kind) == [.request, .statement, .request, .statement])
        #expect(PointTaskReview.activeSources(first).isEmpty)
        let labels = try db.addPointNote(scope: a, generation: generation, requestID: "1", kind: .requirement, detail: "Labels")
        try db.addPointNote(scope: a, generation: generation, requestID: "1", kind: .requirement, detail: "Keyboard")
        try db.addPointNote(scope: a, generation: generation, requestID: "1", kind: .failed,
                            detail: "Button A unreadable", reference: labels.id)
        try db.addPointNote(scope: a, generation: generation, requestID: "1", kind: .wait, detail: "Wait for build")
        let proof = try db.addPointNote(scope: a, generation: generation, requestID: "1", kind: .observed,
                                        detail: "Mac window · two different labels", reference: labels.id)
        for (scope, id) in [(a,"3"),(b,"2"),(b,"1")] {
            #expect(throws: DatabaseError.self) {
                try db.addPointNote(scope: scope, generation: generation, requestID: id,
                                    kind: .observed, detail: "unrelated", reference: labels.id)
            }
        }
        let snapshot = try #require(bridge.loadMessages(sessionId: "A").first { $0.id == "u1" }?.sendInfo?.pointRequest)
        let after = try #require(try db.pointTaskDetails(scope: a, generation: generation, snapshot: snapshot))
        #expect(try db.pointTaskDetails(scope: b, generation: generation, snapshot: snapshot) == nil)
        #expect(after.events.suffix(3).map(\.kind) == [.failed,.wait,.observed])
        #expect(PointTaskReview.rows(after.events).map(\.evidence) == [proof, nil])
        #expect(PointTaskReview.activeSources(after.events).map(\.id) == [labels.id, proof.id])
        let scope = try #require(PointTaskScope(sessionID: "A", projectRoot: root, workspaceRoot: root))
        let before = try db.pointRequestSources(scope: scope, generation: generation, userID: "u1")
        let cross = try db.pointRequestSources(scope: scope, generation: generation, userID: "u2")
        let afterProof = try db.pointRequestSources(scope: scope, generation: generation, userID: "u3")
        #expect(before.isEmpty && cross.isEmpty)
        #expect(afterProof.map(\.id) == [labels.id, proof.id])
        try db.addPointNote(scope: a, generation: generation, requestID: "1", kind: .withdrawn,
                            detail: "Design replaced", reference: labels.id)
        #expect(PointTaskReview.activeSources(try #require(try db.pointEvents(scope: a, generation: generation))).isEmpty)
        #expect(try db.pointEvents(scope: b, generation: generation)?.count == 2)
        let restored = bridge.loadMessages(sessionId: "A").compactMap(\.sendInfo?.pointRequest)
        #expect(restored.map(\.requestID) == ["1","3"])
        try db.deleteMessage(id: "u1")
        #expect(try db.pointEvents(scope: a, generation: generation)?.map(\.requestID) == ["3","3"])
    }

    @Test("Reordered workers use the same new wire bodies and the same evidence order")
    func stableSelection() async throws {
        func pack(_ selections: [(String,String)]) -> SendContextPreparation {
            let parts = [ContextSection(title: "Запрос", body: "Current request")]
                + selections.map { ContextSection(title: $0.0, body: $0.1) }
            let pack = CompiledContextPack(sections: parts, citations: [], unknowns: [],
                manifest: .init(included: [], dropped: [], considered: 0), estimatedTokens: 0,
                text: "unused", memoryIDs: [], ledgerSummary: nil, planStatus: nil, systemPrompt: nil)
            return .init(modelText: pack.text, pack: pack, status: .compiled)
        }
        let initial = await PointMaterialPreparation.prepare(
            pack([("A","one"),("B","two"),("C","outdated"),("X","removed")]), previous: [])
        let next = pack([("D","new"),("B","two"),("История чата","irrelevant"),("A","one"),("C","replacement")])
        for width in [1, 2, 8, 99] {
            let result = await PointMaterialPreparation.prepare(next, previous: initial.materials, workers: width)
            #expect(result.materials.map(\.label) == ["A","B","D","C","X"])
            #expect(result.materials.map(\.status) == [.unchanged,.unchanged,.added,.changed,.missing])
            #expect(result.preparation.pack?.sections.map(\.title) == ["Запрос","A","B","D","C"])
            for stale in ["outdated", "removed", "irrelevant"] {
                #expect(!result.preparation.modelText.contains(stale))
            }
            #expect(result.preparation.modelText.contains("replacement"))
            #expect(SendContextPreparationLogic.replacesRawHistory(result.preparation, priorTurnCount: 1))
        }
        #expect(!SendContextPreparationLogic.replacesRawHistory(next, priorTurnCount: 1))
    }

    @Test("Only selected memory and the current goal have visible source references")
    func referenceReceipt() {
        let kept = ProjectMemoryChunk(id: "1", projectID: root, kind: "decision", text: "Use two labels",
            files: [], tags: [], sourceMessageID: "source-id", createdAt: 101, updatedAt: 102)
        let dropped = ProjectMemoryChunk(id: "2", projectID: root, kind: "decision", text: "Rejected text",
            files: [], tags: [], sourceMessageID: "older-id", createdAt: 101, updatedAt: 102)
        let pack = CompiledContextPack(sections: [
            .init(title: "Память проекта", body: "Use two labels · source-id"),
            .init(title: "Состояние задачи", body: "Verify controls")
        ], citations: [], unknowns: [], manifest: .init(included: [], dropped: [], considered: 0),
            estimatedTokens: 20, text: "", memoryIDs: ["1", "2"], ledgerSummary: "Verify controls",
            planStatus: nil, systemPrompt: nil)
        let items = PointMaterialPreparation.references(pack: pack, candidates: [dropped, kept], goal: "Verify controls")
        #expect(items.map(\.label) == ["Verify controls", "Use two labels"])
        #expect(items.last?.source == "source-id")
        #expect(items.last?.date == Date(timeIntervalSince1970: 102))
        #expect(PointMaterialPreparation.references(pack: pack, candidates: [dropped], goal: "Old goal").isEmpty)
    }

    @Test("A copied request, an edited prompt and a different root cannot reuse evidence")
    func identifiersAndRedaction() {
        let snapshot = example("A", "One", id: "X")
        #expect(snapshot.belongs(to: "A", projectRoot: root, userID: "uX", prompt: "One"))
        #expect(!snapshot.belongs(to: "B", projectRoot: root, userID: "uX", prompt: "One"))
        #expect(!snapshot.belongs(to: "A", projectRoot: root + "/other", userID: "uX", prompt: "One"))
        #expect(!snapshot.belongs(to: "A", projectRoot: root, userID: "uX", prompt: "Two"))
        #expect(!snapshot.belongs(to: "A", projectRoot: root, userID: "uY", prompt: "One"))
        #expect(PointTaskEvent.excerpt("Show both\nAuthorization: Bearer SYNTHETIC\napi_key=FAKE") == "Show both")
        #expect(PointTaskEvent.excerpt(String(repeating: "x", count: 2000)).count == 320)
    }
}
