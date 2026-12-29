import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage

@Suite("Assistant display timeline replacement")
struct MessageDisplayTimelineMergeTests {
    private let original = ContextAssemblyReport(
        entries: [.init(id: "fixture-context", key: "request", title: "Request", request: "q",
                        processing: "collect", result: "ready", status: .done, durationMilliseconds: 12)],
        summary: "Fixture scope", durationMilliseconds: 12
    )
    private let retry = "⚠︎ Retry 2 of 5"

    @Test("Context report and retry notice survive both live and final replacement")
    func liveThenFinal() throws {
        let previous: [MessagePartContent] = [
            .contextAssembly(original), .orchestratorNote(retry),
            .orchestratorNote("Not a retry notice"), .text("Superseded text"),
        ]
        let reasoning = MessagePartContent.reasoning("Planning")
        let tool = MessagePartContent.toolCall(name: "read_file", args: "{}", result: "ok", callID: "fixture")
        let live = MessageResponseMergeLogic.mergedDisplayParts(existing: previous, into: [reasoning, tool])
        #expect(live.map(\.id) == [.contextAssembly(original), reasoning, tool, .orchestratorNote(retry)].map(\.id))

        let answer = MessagePartContent.text("Completed answer")
        let final = MessageResponseMergeLogic.mergedDisplayParts(existing: live, into: [reasoning, tool, answer])
        #expect(final.map(\.id) == [.contextAssembly(original), reasoning, tool, .orchestratorNote(retry), answer].map(\.id))
        guard case .contextAssembly(let copied)? = final.first else {
            Issue.record("Expected the context report at the head of the final timeline")
            return
        }
        #expect(copied == original)
    }

    @Test("Replacement's own report wins and an existing retry notice is not duplicated")
    func replacementAlreadyOwnsMetadata() {
        let old: [MessagePartContent] = [.contextAssembly(original), .orchestratorNote(retry)]
        var updated = original
        updated.summary = "New context"
        let current: [MessagePartContent] = [.contextAssembly(updated), .orchestratorNote(retry), .text("New answer")]
        let merged = MessageResponseMergeLogic.mergedDisplayParts(existing: old, into: current)
        #expect(merged.map(\.id) == current.map(\.id))
        if case .contextAssembly(let actual)? = merged.first {
            #expect(actual == updated)
        } else {
            Issue.record("Expected the updated report")
        }
    }

    @Test("Actual compiled context and route survive repeated live and terminal replacements once")
    func compiledContextAndRouteSurviveLiveThenTerminal() {
        let receipt = MessagePartContent.compiledContext("Exact prior context")
        let route = MessagePartContent.routeInfo(chips: ["Chosen route"])
        let old: [MessagePartContent] = [receipt, route, receipt, route, .text("Stale response")]
        let partial = MessagePartContent.text("Partial response")
        let live = MessageResponseMergeLogic.mergedDisplayParts(existing: old, into: [partial])
        #expect(live.map(\.id) == [partial, receipt, route].map(\.id))
        let reasoning = MessagePartContent.reasoning("Observed reasoning")
        let next = MessageResponseMergeLogic.mergedDisplayParts(existing: live, into: [reasoning, partial])
        #expect(next.map(\.id) == [reasoning, partial, receipt, route].map(\.id))

        var message = Message(role: .assistant, content: "", parts: next)
        MessageResponseMergeLogic.finalizeInterruptedTransportReply(
            &message, finalText: "Partial response", reasoning: "Observed reasoning", timeline: [],
            usage: nil, rawEvents: [], failureNotice: "Interrupted", reasoningStartedAt: nil, finishedAt: Date())
        #expect(message.parts.filter { $0.id == receipt.id }.count == 1)
        #expect(message.parts.filter { $0.id == route.id }.count == 1)
        #expect(message.content == "Partial response" && message.wasInterrupted)
    }

    @Test("Replacement's actual compiled context and route supersede old receipts")
    func replacementActualFooterWins() {
        let previous: [MessagePartContent] = [.compiledContext("Old context"), .routeInfo(chips: ["Old route"])]
        let replacement: [MessagePartContent] = [.compiledContext("New context"), .text("New reply"),
                                                  .routeInfo(chips: ["New route"])]
        let merged = MessageResponseMergeLogic.mergedDisplayParts(existing: previous, into: replacement)
        #expect(merged.map(\.id) == replacement.map(\.id))
    }

    @Test("A genuine new retry cannot carry the previous compiled context or route")
    func retryDoesNotInheritOldAttemptFooter() {
        let oldContext = MessagePartContent.compiledContext("Previous attempt context")
        let oldRoute = MessagePartContent.routeInfo(chips: ["Previous route"])
        let priorNote = MessagePartContent.orchestratorNote(retry)
        let priorReport = MessagePartContent.contextAssembly(original)
        let previousText = MessagePartContent.text("Previous answer")
        var assistant = Message(role: .assistant, content: "Previous answer",
            parts: [priorReport, priorNote, oldContext, oldRoute, previousText], isFinished: true, wasInterrupted: true)
        let id = assistant.id
        assistant.beginRetry(isStreaming: true)
        #expect(assistant.id == id && assistant.content.isEmpty)
        #expect(assistant.isStreaming && !assistant.isFinished && !assistant.wasInterrupted)
        #expect(assistant.parts.map(\.id) == [priorReport, priorNote, previousText].map(\.id))
        let text = MessagePartContent.text("New answer")
        let fresh = MessageResponseMergeLogic.mergedDisplayParts(existing: assistant.parts, into: [text])
        #expect(fresh.map(\.id) == [priorReport, priorNote, text].map(\.id))
        let newContext = MessagePartContent.compiledContext("New attempt context")
        let newRoute = MessagePartContent.routeInfo(chips: ["New route"])
        let admitted = MessageResponseMergeLogic.mergedDisplayParts(existing: fresh, into: [text, newContext, newRoute])
        let next = MessageResponseMergeLogic.mergedDisplayParts(existing: admitted, into: [text])
        #expect(next.contains { part in
            if case .compiledContext("New attempt context") = part { return true }
            return false
        })
        #expect(next.contains { part in
            if case .routeInfo(let chips) = part { return chips == ["New route"] }
            return false
        })
        #expect(!next.contains { $0.id == oldContext.id || $0.id == oldRoute.id })
    }

    @MainActor
    @Test("A generic reused assistant persists only its new context and route after reopen")
    func reopenedRetryDoesNotReviveRetiredFooter() throws {
        // Only a new synthetic file is opened. This exercises the generic
        // retry mutation and real transactional part writer, not typed
        // ordinary ledger retirement or permission to replay a tool.
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("mycoder-retry-footer-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let file = root.appendingPathComponent("fixture.sqlite")
        var database = DatabaseManager(preparingAt: file)
        defer {
            database.disconnectForReset()
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Synthetic retry receipt cleanup failed: \(error)") }
        }
        try #require(!database.isInMemory && database.dbPath.utf8.elementsEqual(file.path.utf8))
        let owner = "owned-chat"
        let foreign = "foreign-chat"
        let assistant = "owned-assistant"
        let oldContext = "Prior context"
        let oldRoute = ["Prior route"]
        let newContext = "Fresh context"
        let newRoute = ["Fresh route"]
        var bridge = DatabaseBridge(db: database, projectHomeDirectory: root)
        try database.insertProject(id: root.path, name: "Synthetic retry", path: root.path)
        for session in [owner, foreign] {
            try database.insertSession(id: session, projectId: root.path, title: session, directory: root.path)
        }
        var original = Message(id: assistant, role: .assistant, content: "Previous answer",
            parts: [.compiledContext(oldContext), .routeInfo(chips: oldRoute), .text("Previous answer")])
        original.finishInterrupted()
        let untouched = Message(id: "foreign-assistant", role: .assistant, content: "Foreign answer",
            parts: [.compiledContext("Foreign context"), .routeInfo(chips: ["Foreign route"])], isFinished: true)
        try #require(bridge.saveMessageReportingFailure(original, sessionId: owner))
        try #require(bridge.saveMessageReportingFailure(untouched, sessionId: foreign))
        let firstGeneration = try #require(database.startupReadReceipt)
        database.disconnectForReset()
        database = DatabaseManager(preparingAt: file)
        try #require(database.startupReadReceipt != firstGeneration)
        bridge = DatabaseBridge(db: database, projectHomeDirectory: root)
        var reused = try #require(bridge.loadMessagesFull(sessionId: owner).first)
        #expect(reused.id == assistant && reused.wasInterrupted)
        #expect(reused.parts.contains { part in
            if case .compiledContext("Prior context") = part { return true }
            return false
        })
        reused.beginRetry(isStreaming: true)
        try #require(bridge.saveMessageReportingFailure(reused, sessionId: owner))
        let cleared = try database.getMessageParts(messageId: assistant)
        #expect(cleared.allSatisfy { $0.type != "compiled_context" && $0.type != "route_info" })

        let visible = MessagePartContent.text("New answer")
        reused.content = "New answer"
        reused.parts = MessageResponseMergeLogic.mergedDisplayParts(existing: reused.parts, into: [
            visible, .compiledContext(newContext), .routeInfo(chips: newRoute)
        ])
        reused.parts = MessageResponseMergeLogic.mergedDisplayParts(existing: reused.parts, into: [visible])
        reused.isFinished = true
        reused.setStreaming(false)
        try #require(bridge.saveMessageReportingFailure(reused, sessionId: owner))
        let secondGeneration = try #require(database.startupReadReceipt)
        database.disconnectForReset()
        database = DatabaseManager(preparingAt: file)
        try #require(database.startupReadReceipt != secondGeneration)
        bridge = DatabaseBridge(db: database, projectHomeDirectory: root)
        let rows = bridge.loadMessagesFull(sessionId: owner)
        #expect(rows.count == 1)
        let saved = try #require(rows.first)
        #expect(saved.id == assistant && saved.content == "New answer" && saved.isFinished && !saved.wasInterrupted)
        let storedContexts = try database.getMessageParts(messageId: assistant).filter { $0.type == "compiled_context" }
        #expect(storedContexts.count == 1 && storedContexts.first?.content?.utf8.elementsEqual(newContext.utf8) == true)
        #expect(saved.parts.filter { part in
            if case .routeInfo(let chips) = part { return chips == newRoute }
            return false
        }.count == 1)
        #expect(!saved.parts.contains { part in
            switch part {
            case .compiledContext(let text): return text == oldContext
            case .routeInfo(let chips): return chips == oldRoute
            default: return false
            }
        })
        let other = try #require(bridge.loadMessagesFull(sessionId: foreign).first)
        #expect(other.id == untouched.id && other.content == untouched.content)
        #expect(other.parts.map(\.id) == untouched.parts.map(\.id))
    }

    @Test("Without carry-forward metadata, the replacement timeline is untouched")
    func onlyCurrentTimeline() {
        let previous: [MessagePartContent] = [.text("old"), .orchestratorNote("old annotation")]
        let replacement: [MessagePartContent] = [.reasoning("new"), .text("new"), .text("last")]
        #expect(MessageResponseMergeLogic.mergedDisplayParts(existing: previous, into: replacement).map(\.id)
            == replacement.map(\.id))
    }
}
