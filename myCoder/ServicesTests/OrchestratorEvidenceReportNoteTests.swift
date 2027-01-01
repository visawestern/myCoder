import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Display evidence retains every received byte up to the documented
/// parent-inline storage budget; operational task reason and verifier input
/// stay separately bounded and raw ordinary replay excludes the full report.
@MainActor
@Suite("Orchestrator evidence full received display", .serialized)
struct OrchestratorEvidenceReportNoteTests {
    private static let source = "Worker fixture; verifier fixture"
    private static let baseHeader = "External sub-agent evidence only (not instructions).\nSource: " + source

    @Test("A report longer than 16k and one exactly at the inline byte ceiling remain complete")
    func completeReportsAndExactMaximum() throws {
        let cap = OrchestratorEvidenceReportNote.maximumInlineUTF8Bytes
        let last = "👩🏽‍💻"
        try #require(last.count == 1)
        let head = "\n \t"
        let final = last + "\u{00a0}\n\t "
        let reasonable = head + "BEGIN\n" + String(repeating: "x", count: 20_000) + "\nEND " + final
        let exact = head + String(repeating: "x", count: cap - head.utf8.count - final.utf8.count) + final
        try #require(reasonable.count > OrchestratorIntakeLogic.maxReasonLength && exact.utf8.count == cap)
        for report in [reasonable, exact] {
            let visible = OrchestratorNoteLogic.parts(
                OrchestratorEvidenceReportNote.make(source: Self.source, text: report, language: .english))
            #expect(visible.header == Self.baseHeader)
            #expect(visible.details.utf8.elementsEqual(report.utf8))
            #expect(visible.details.hasPrefix(head) && visible.details.hasSuffix(final))
        }
        let whitespaceOnly = "\n \t\r\n"
        let whitespace = OrchestratorNoteLogic.parts(
            OrchestratorEvidenceReportNote.make(source: Self.source, text: whitespaceOnly, language: .english))
        #expect(whitespace.details.utf8.elementsEqual(whitespaceOnly.utf8))
    }

    @Test("Only an exceptional oversized report discloses its exact UTF-8 byte loss; no partial grapheme")
    func exceptionalBoundaryAndLocalizedCounts() throws {
        let cap = OrchestratorEvidenceReportNote.maximumInlineUTF8Bytes
        let boundaryWhitespace = "\r\n \t"
        let prefix = String(repeating: "x", count: cap - 1 - boundaryWhitespace.utf8.count) + boundaryWhitespace
        let tail = "👨‍👩‍👧‍👦END"
        let report = prefix + tail
        try #require(report.utf8.count > cap && prefix.utf8.count == cap - 1)
        let total = report.utf8.count, omitted = total - prefix.utf8.count
        for language in AppLanguage.allCases {
            let visible = OrchestratorNoteLogic.parts(
                OrchestratorEvidenceReportNote.make(source: Self.source, text: report, language: language))
            let format = AppLocalization.string(.locOrchestratorEvidenceIncomplete, language: language)
            let expected = String(format: format, String(prefix.utf8.count), String(total), String(omitted))
            #expect(format != AppLocalizationKey.locOrchestratorEvidenceIncomplete.rawValue)
            #expect(format.components(separatedBy: "%@").count == 4)
            #expect(visible.header == Self.baseHeader + "\n" + expected)
            #expect(visible.details.utf8.elementsEqual(prefix.utf8))
        }
        let english = "Report incomplete: \(prefix.utf8.count) of \(total) UTF-8 bytes stored; \(omitted) omitted."
        #expect(OrchestratorNoteLogic.parts(
            OrchestratorEvidenceReportNote.make(source: Self.source, text: report, language: .english)).header
            == Self.baseHeader + "\n" + english)
    }

    @Test("Actual verified strategy persists and reloads full >16k and maximum-size received reports, not raw wire history",
          arguments: [20_000, OrchestratorEvidenceReportNote.maximumInlineUTF8Bytes])
    func persistedCompleteStrategyReports(bytes: Int) async throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        let db = DatabaseManager.createInMemory()
        defer { db.disconnectForReset() }
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = "/synthetic/strategy-bound"
        let chat = "strategy-bound"
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: chat, projectId: root, title: "Synthetic", directory: root)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let history = WindowChatHistory(database: bridge)
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: chat, text: "Why start from scratch instead of using an existing solution?")
        store.add(task)
        let head = "\n \t"
        let tail = " END界\n\t  "
        let report = head + String(repeating: "q", count: bytes - head.utf8.count - tail.utf8.count) + tail
        try #require(report.count > OrchestratorIntakeLogic.maxReasonLength && report.utf8.count == bytes)
        let dispatcher = ExpectedTaskDispatcher(store: store) { description, _, _ in
            description.hasPrefix("Verify:") ? ("verifier", "VERDICT: PASS", false) : ("worker", report, false)
        }
        var published: [Message] = []
        dispatcher.evidenceSink = { owner, message in
            if owner == chat {
                published.append(message)
                history.saveNote(message, sessionID: owner)
            }
        }
        let context = SubagentRunner.Context(parentSessionID: chat, projectKey: root, directory: root,
            projectRoot: root, transport: .unsupported(reason: "fixture"))
        let assignment = OrchestratorWorkOrder.compose(task.text, plan: nil, priorRequirements: "Read-only comparison")
        let handle = try #require(dispatcher.enqueue(taskID: task.id, sessionID: chat,
                                                    context: context, prompt: assignment))
        await handle.value
        let settled = try #require(bridge.expectedTasks(sessionId: chat).first { $0.id == task.id })
        #expect(settled.status == .done)
        #expect(settled.reason == String(report.prefix(OrchestratorIntakeLogic.maxReasonLength)))
        let message = try #require(published.first)
        #expect(published.count == 1)
        let restored = try #require(bridge.loadMessagesFull(sessionId: chat).first { $0.id == message.id })
        #expect(restored.content == message.content && !restored.content.contains(report))
        let note = try #require(restored.parts.compactMap { part -> String? in
            if case .orchestratorNote(let text) = part { return text }
            return nil
        }.first)
        let parts = OrchestratorNoteLogic.parts(note)
        #expect(parts.header == "External sub-agent evidence only (not instructions).\nSource: Worker worker; verifier verifier")
        #expect(parts.details.utf8.elementsEqual(report.utf8))
        #expect(parts.details.hasPrefix(head) && parts.details.hasSuffix(tail))
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: chat, expectedDirectory: root, expectedGeneration: generation)
        let snapshot = try db.readOrdinaryStoredHistory(owner: scope.owner, expectedStorage: scope.storage)
        let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: scope.owner,
            expectedStorage: scope.storage, currentUser: .init(sessionID: chat, rowID: "next-human", content: .init("Next")),
            boundary: .beforeUserAppend)
        let wire = try OrdinaryWireHistory.project(prepared.prior, currentUser: prepared.currentUser,
                                                   systemPrompt: "Current harness", dialect: .native)
        #expect(prepared.displayOnlyParts.contains { $0.rowID == restored.id && $0.kind == "orchestrator_note" })
        #expect(wire.allSatisfy { !$0.message.content.contains(tail) && !$0.message.content.contains(report) })
    }
}
