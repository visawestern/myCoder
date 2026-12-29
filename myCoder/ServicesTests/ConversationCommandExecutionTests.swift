import Foundation
import Synchronization
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderServices

/// The actual post-admission functions used by the chat view, with a fake
/// transport and isolated store. No native window, route selection or model.
@MainActor
@Suite("Manual conversation command execution", .serialized, .timeLimit(.minutes(1)))
struct ConversationCommandExecutionTests {
    private enum FixtureFailure: Error { case rejected }

    private func makeStore(singleMessage: Bool = false, emptyA: Bool = false) throws -> (MessageStore, [Message], [Message]) {
        try #require(TestRunDetector.isRunningTests)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-conversation-command-\(UUID().uuidString)")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        try db.insertSession(id: "fixture-a", projectId: ChatSession.standaloneProjectKey,
                             title: "Synthetic A", directory: "")
        try db.insertSession(id: "fixture-b", projectId: ChatSession.standaloneProjectKey,
                             title: "Synthetic B", directory: "")
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        store.currentSessionID = "fixture-a"
        let rowsA = [Message(role: .user, content: "synthetic question A", isFinished: true),
                     Message(role: .assistant, content: "synthetic answer A", isFinished: true)]
        let a = emptyA ? [] : (singleMessage ? Array(rowsA.prefix(1)) : rowsA)
        let b = [Message(role: .user, content: "synthetic B", isFinished: true)]
        for row in a { store.append(row, to: "fixture-a") }
        for row in b { store.append(row, to: "fixture-b") }
        expectStoredRows(store, sessionID: "fixture-a", matching: a)
        expectStoredRows(store, sessionID: "fixture-b", matching: b)
        return (store, a, b)
    }

    /// Read via the injected real in-memory SQLite bridge, not the mounted feed.
    private func expectStoredRows(_ store: MessageStore, sessionID: String, matching expected: [Message]) {
        let rows = store.dbBridge.loadMessageTail(sessionId: sessionID, take: nil)
        #expect(store.dbBridge.messageCount(sessionId: sessionID) == expected.count)
        #expect(rows.count == expected.count)
        #expect(Set(rows.map(\.id)) == Set(expected.map(\.id)))
        for row in expected {
            let persisted = rows.first { $0.id == row.id }
            #expect(persisted?.role == row.role)
            #expect(persisted?.content == row.content)
            #expect(persisted.map(ConversationCompactionLogic.isSummary) == ConversationCompactionLogic.isSummary(row))
        }
    }

    @Test("Summary leaves the full model history; compact appends a marked cut and note")
    func separateCommands() async throws {
        let (plainStore, plainOriginal, plainB) = try makeStore(singleMessage: true)
        let prompts = Mutex<[String]>([])
        let plain = await ConversationCommandExecution.summarize(
            history: plainOriginal, maxTokens: 2_000,
            transport: { prompt in prompts.withLock { $0.append(prompt) }; return "  plain result  " },
            ownerIsCurrent: { plainStore.currentSessionID == "fixture-a" },
            append: { plainStore.append($0, to: "fixture-a") })
        #expect(plain == .summarized)
        let plainRows = plainStore.messages(in: "fixture-a")
        #expect(Array(plainRows.prefix(plainOriginal.count)).map(\.id) == plainOriginal.map(\.id))
        #expect(plainRows.count == plainOriginal.count + 1)
        #expect(plainRows.last?.content == "plain result" && plainRows.last?.role == .assistant)
        #expect(!plainRows.contains(where: ConversationCompactionLogic.isSummary))
        #expect(ConversationCompactionLogic.historyForModel(plainRows).map(\.id) == plainRows.map(\.id))
        #expect(plainStore.messages(in: "fixture-b").map(\.id) == plainB.map(\.id))
        expectStoredRows(plainStore, sessionID: "fixture-a", matching: plainRows)
        expectStoredRows(plainStore, sessionID: "fixture-b", matching: plainB)

        let (compactStore, compactOriginal, compactB) = try makeStore()
        let outcome = await ConversationCommandExecution.compact(
            history: compactOriginal, reason: "manual /compact", maxTokens: 2_000,
            transport: { prompt in prompts.withLock { $0.append(prompt) }; return "  compact result  " },
            ownerIsCurrent: { compactStore.currentSessionID == "fixture-a" },
            append: { compactStore.append($0, to: "fixture-a") })
        guard case let .compacted(summaryID, noticeID, _, _) = outcome else {
            Issue.record("Expected the actual compact execution to return two append IDs")
            return
        }
        let compactRows = compactStore.messages(in: "fixture-a")
        #expect(Array(compactRows.prefix(compactOriginal.count)).map(\.id) == compactOriginal.map(\.id))
        #expect(compactRows.count == compactOriginal.count + 2)
        let shortcut = ConversationCompactionLogic.historyForModel(compactRows)
        #expect(shortcut.map(\.id) == [summaryID, noticeID])
        #expect(shortcut.first.map(ConversationCompactionLogic.isSummary) == true)
        #expect(shortcut.first?.content.contains("compact result") == true)
        #expect(compactStore.messages(in: "fixture-b").map(\.id) == compactB.map(\.id))
        expectStoredRows(compactStore, sessionID: "fixture-a", matching: compactRows)
        expectStoredRows(compactStore, sessionID: "fixture-b", matching: compactB)
        let recorded = prompts.withLock { $0 }
        #expect(recorded.count == 2)
        #expect(recorded.first?.contains("synthetic question A") == true)
        #expect(recorded.first?.contains("synthetic answer A") == false)
        #expect(recorded.last?.contains("synthetic answer A") == true)
        #expect(recorded.allSatisfy { !$0.contains("synthetic B") })
    }

    @Test("Empty/short history and unsupported local routes do not authorize a local compaction")
    func admissionAndEmptyHistory() async throws {
        let (store, original, other) = try makeStore(singleMessage: true)
        let calls = Mutex(0)
        let transport: ConversationSummarizer.Transport = { _ in calls.withLock { $0 += 1 }; return "unreachable" }
        let (emptyStore, emptyOriginal, emptyOther) = try makeStore(emptyA: true)
        let empty = await ConversationCommandExecution.summarize(
            history: emptyOriginal, maxTokens: 2_000, transport: transport, ownerIsCurrent: { true },
            append: { emptyStore.append($0, to: "fixture-a") })
        let emptyCompact = await ConversationCommandExecution.compact(
            history: emptyOriginal, reason: "manual /compact", maxTokens: 2_000,
            transport: transport, ownerIsCurrent: { true },
            append: { emptyStore.append($0, to: "fixture-a") })
        let short = await ConversationCommandExecution.compact(
            history: original, reason: "manual /compact", maxTokens: 2_000,
            transport: transport, ownerIsCurrent: { true },
            append: { store.append($0, to: "fixture-a") })
        #expect(empty == .emptyHistory && emptyCompact == .nothingToCompact && short == .nothingToCompact)
        #expect(emptyStore.messages(in: "fixture-a").isEmpty)
        expectStoredRows(emptyStore, sessionID: "fixture-a", matching: emptyOriginal)
        expectStoredRows(emptyStore, sessionID: "fixture-b", matching: emptyOther)
        let callCount = calls.withLock { $0 }
        #expect(callCount == 0)
        #expect(store.messages(in: "fixture-a").map(\.id) == original.map(\.id))
        expectStoredRows(store, sessionID: "fixture-a", matching: original)
        expectStoredRows(store, sessionID: "fixture-b", matching: other)
        for route in [SendRoute.none, .acp, .mimoServe] {
            #expect(!ConversationCommandExecution.supportsLocalHistory(route: route, perRole: false))
            #expect(ConversationCommandExecution.supportsLocalHistory(route: route, perRole: true))
        }
        #expect(ConversationCommandExecution.supportsLocalHistory(
            route: .openAICompatible(baseURL: "https://fixture.invalid", apiKey: nil, model: "fixture"),
            perRole: false))
    }

    @Test("Transport error or blank reply cannot append a result or alter the original model history")
    func failurePreservesHistory() async throws {
        let (store, original, other) = try makeStore()
        let transports: [ConversationSummarizer.Transport] = [{ _ in throw FixtureFailure.rejected }, { _ in " \n " }]
        for transport in transports {
            let plain = await ConversationCommandExecution.summarize(
                history: original, maxTokens: 2_000, transport: transport, ownerIsCurrent: { true },
                append: { store.append($0, to: "fixture-a") })
            let compact = await ConversationCommandExecution.compact(
                history: original, reason: "manual /compact", maxTokens: 2_000, transport: transport,
                ownerIsCurrent: { true }, append: { store.append($0, to: "fixture-a") })
            guard case .failed = plain, case .failed = compact else {
                Issue.record("Both actual execution functions must report failure"); continue
            }
            #expect(store.messages(in: "fixture-a").map(\.id) == original.map(\.id))
            #expect(ConversationCompactionLogic.historyForModel(store.messages(in: "fixture-a")).map(\.id)
                    == original.map(\.id))
            #expect(store.messages(in: "fixture-b").map(\.id) == other.map(\.id))
            expectStoredRows(store, sessionID: "fixture-a", matching: original)
            expectStoredRows(store, sessionID: "fixture-b", matching: other)
        }
    }

    @Test("An already stale owner does not invoke the transport for either command")
    func staleAtAdmission() async throws {
        let (store, original, other) = try makeStore()
        let calls = Mutex(0)
        let transport: ConversationSummarizer.Transport = { _ in calls.withLock { $0 += 1 }; return "unreachable" }
        store.currentSessionID = "fixture-b"
        let plain = await ConversationCommandExecution.summarize(
            history: original, maxTokens: 2_000, transport: transport,
            ownerIsCurrent: { store.currentSessionID == "fixture-a" },
            append: { store.append($0, to: "fixture-a") })
        let compact = await ConversationCommandExecution.compact(
            history: original, reason: "manual /compact", maxTokens: 2_000, transport: transport,
            ownerIsCurrent: { store.currentSessionID == "fixture-a" },
            append: { store.append($0, to: "fixture-a") })
        #expect(plain == .cancelled && compact == .cancelled)
        let callCount = calls.withLock { $0 }
        #expect(callCount == 0)
        #expect(store.messages(in: "fixture-a").map(\.id) == original.map(\.id))
        #expect(store.messages(in: "fixture-b").map(\.id) == other.map(\.id))
        expectStoredRows(store, sessionID: "fixture-a", matching: original)
        expectStoredRows(store, sessionID: "fixture-b", matching: other)
    }

    @Test("A delayed fake result cannot publish after cancellation or a retired A→B→A visit")
    func staleOwnerCannotPublish() async throws {
        for compact in [false, true] {
            for cancelledByUser in [false, true] {
                let (store, original, other) = try makeStore()
                let initialVisit = UUID()
                var visibleVisit = initialVisit
                let gate = DelayedConversationReply()
                let task = Task { @MainActor in
                    let ownerIsCurrent: @MainActor () -> Bool = {
                        visibleVisit == initialVisit && store.currentSessionID == "fixture-a"
                    }
                    if compact {
                        return await ConversationCommandExecution.compact(
                            history: original, reason: "manual /compact", maxTokens: 2_000,
                            transport: { _ in await gate.reply() }, ownerIsCurrent: ownerIsCurrent,
                            append: { store.append($0, to: "fixture-a") }) == .cancelled
                    }
                    return await ConversationCommandExecution.summarize(
                        history: original, maxTokens: 2_000, transport: { _ in await gate.reply() },
                        ownerIsCurrent: ownerIsCurrent, append: { store.append($0, to: "fixture-a") }) == .cancelled
                }
                let deadline = ContinuousClock.now + .seconds(3)
                while !(await gate.started) && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(5))
                }
                let started = await gate.started
                if !started {
                    task.cancel()
                    await gate.release()
                    _ = await task.value
                    Issue.record("The synthetic transport did not start")
                    continue
                }
                if cancelledByUser {
                    task.cancel()
                } else {
                    store.currentSessionID = "fixture-b"
                    visibleVisit = UUID()
                    store.currentSessionID = "fixture-a"
                    visibleVisit = UUID()
                }
                await gate.release()
                let cancelled = await task.value
                #expect(cancelled)
                #expect(store.messages(in: "fixture-a").map(\.id) == original.map(\.id))
                #expect(store.messages(in: "fixture-b").map(\.id) == other.map(\.id))
                expectStoredRows(store, sessionID: "fixture-a", matching: original)
                expectStoredRows(store, sessionID: "fixture-b", matching: other)
            }
        }
    }
}

/// Local gate waits for the fake transport to start before a synthetic visit changes.
private actor DelayedConversationReply {
    private(set) var started = false
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func reply() async -> String {
        started = true
        if !released { await withCheckedContinuation { waiters.append($0) } }
        return "synthetic stale response"
    }

    func release() {
        released = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
