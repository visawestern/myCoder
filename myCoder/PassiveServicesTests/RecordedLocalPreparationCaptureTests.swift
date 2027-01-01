import Combine
import Foundation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage

@MainActor
@Suite("Observed local preparation ownership, not physical attempts")
struct RecordedLocalPreparationCaptureTests {
    @Test("Actual new busy retry has distinct preparation ordinal on the same assistant row")
    func successiveLocalPreparations() throws {
        let phases = TurnPhaseCenter()
        let firstSeed = try #require(RecordedLocalPreparationCapture.capture(
            retryCount: 0, retryPlan: nil, retryTurn: nil, phases: phases,
            sessionID: "chat", assistantID: "answer", messageID: "request"))
        let firstTurn = phases.begin(sessionID: "chat", assistantID: "answer")
        let firstTime = Date(timeIntervalSinceReferenceDate: 1.25)
        let firstReceipt = try #require(firstSeed.observe(turn: firstTurn, phases: phases, observedAt: firstTime))
        let first = try #require(firstReceipt.value(for: firstTurn, phases: phases))
        #expect(first.ordinal == 1 && first.kind == .initial && first.observedAt == firstTime)
        let firstHistory = try #require(RecordedLocalPreparationAttempts([first]))

        let requesting = phases.move(to: .requesting, for: firstTurn)
        try #require(requesting)
        let waiting = phases.move(to: .retrying(attempt: 2, at: firstTime.addingTimeInterval(1)), for: firstTurn)
        try #require(waiting)
        let plan = SessionBusyRetryLogic.RetryPlan(retryCount: 1, sessionID: "chat",
            assistantMessageID: "answer", messageID: "request")
        let secondSeed = try #require(RecordedLocalPreparationCapture.capture(
            retryCount: 1, retryPlan: plan, retryTurn: firstTurn, phases: phases,
            sessionID: "chat", assistantID: "answer", messageID: "request"))
        #expect(secondSeed.observe(turn: firstTurn, phases: phases) == nil)
        let secondTurn = phases.begin(sessionID: "chat", assistantID: "answer", continuing: firstTurn)
        #expect(firstReceipt.value(for: secondTurn, phases: phases) == nil)
        #expect(firstReceipt.value(for: firstTurn, phases: phases) == nil)
        let secondTime = Date(timeIntervalSinceReferenceDate: 2.5)
        let secondReceipt = try #require(secondSeed.observe(turn: secondTurn, phases: phases, observedAt: secondTime))
        let second = try #require(secondReceipt.value(for: secondTurn, phases: phases))
        #expect(secondSeed.observe(turn: secondTurn, phases: phases) == nil)
        #expect(second.ordinal == 2 && second.kind == .busyRetry && second.observedAt == secondTime)
        #expect(firstHistory.appending(second).observations == [first, second])
        #expect(firstHistory.appending(first) == firstHistory)
        let cancelled = phases.move(to: .cancelled, for: secondTurn)
        try #require(cancelled)
        #expect(secondReceipt.value(for: secondTurn, phases: phases) == nil)
    }

    @Test("Only exact existing planned and observed retry count can produce a preparation observation")
    func invalidRetryCannotBeReported() {
        let phases = TurnPhaseCenter()
        let session = "chat-e\u{0301}", alias = "chat-\u{00e9}"
        let old = phases.begin(sessionID: session, assistantID: "answer")
        _ = phases.move(to: .requesting, for: old)
        _ = phases.move(to: .retrying(attempt: 2, at: Date()), for: old)
        let plan = SessionBusyRetryLogic.RetryPlan(retryCount: 1, sessionID: session,
            assistantMessageID: "answer", messageID: "request")
        #expect(session == alias && !session.utf8.elementsEqual(alias.utf8))
        #expect(RecordedLocalPreparationCapture.capture(retryCount: 1, retryPlan: plan, retryTurn: old, phases: phases,
            sessionID: alias, assistantID: "answer", messageID: "request") == nil)
        #expect(RecordedLocalPreparationCapture.capture(retryCount: 1, retryPlan: plan, retryTurn: old, phases: phases,
            sessionID: session, assistantID: "answer", messageID: "other-request") == nil)
        #expect(RecordedLocalPreparationCapture.capture(retryCount: 2, retryPlan: plan, retryTurn: old, phases: phases,
            sessionID: session, assistantID: "answer", messageID: "request") == nil)
        _ = phases.move(to: .retrying(attempt: nil, at: Date()), for: old)
        #expect(RecordedLocalPreparationCapture.capture(retryCount: 1, retryPlan: plan, retryTurn: old, phases: phases,
            sessionID: session, assistantID: "answer", messageID: "request") == nil)
        _ = phases.begin(sessionID: session, assistantID: "answer")
        #expect(RecordedLocalPreparationCapture.capture(retryCount: 1, retryPlan: plan, retryTurn: old, phases: phases,
            sessionID: session, assistantID: "answer", messageID: "request") == nil)
    }

    @Test("Actual append rejects a feed-key alias installed by its synchronous observer")
    func appendObservationAfterPublication() throws {
        let session = "chat-e\u{0301}", alias = "chat-\u{00e9}"
        let fixture = try storeFixture(session: session)
        let seed = try #require(RecordedLocalPreparationCapture.capture(
            retryCount: 0, retryPlan: nil, retryTurn: nil, phases: fixture.phases,
            sessionID: session, assistantID: "answer", messageID: "request"))
        let turn = fixture.phases.begin(sessionID: session, assistantID: "answer")
        let receipt = try #require(seed.observe(turn: turn, phases: fixture.phases))
        var replaced = false, sawAlias = false
        let observer = fixture.store.objectWillChange.sink { _ in
            guard !replaced else { return }
            replaced = true
            let feed = fixture.store.feeds.removeValue(forKey: session) ?? .init()
            fixture.store.feeds[alias] = feed
            sawAlias = fixture.store.feeds.keys.contains { $0.utf8.elementsEqual(alias.utf8) }
        }
        fixture.store.append(Message(id: "answer", role: .assistant, content: "Stored"),
            to: session, recordingLocalPreparation: .init(receipt: receipt, phases: fixture.phases))
        withExtendedLifetime(observer) {}
        #expect(replaced && sawAlias)
        let row = try #require(fixture.store.messages(in: session).first)
        #expect(row.content == "Stored" && row.recordedLocalPreparationAttempts == nil)
        let saved = try #require(fixture.bridge.loadMessages(sessionId: session).first)
        #expect(saved.content == "Stored" && saved.recordedLocalPreparationAttempts == nil)
    }

    @Test("Actual retry writes only while its exact post-publication feed is still owned",
          arguments: [false, true])
    func retryObservationAfterPublication(aliasSwap: Bool) throws {
        let session = "chat-e\u{0301}", alias = "chat-\u{00e9}"
        let fixture = try storeFixture(session: session)
        let initial = try #require(RecordedLocalPreparationCapture.capture(
            retryCount: 0, retryPlan: nil, retryTurn: nil, phases: fixture.phases,
            sessionID: session, assistantID: "answer", messageID: "request"))
        let first = fixture.phases.begin(sessionID: session, assistantID: "answer")
        let firstReceipt = try #require(initial.observe(turn: first, phases: fixture.phases))
        fixture.store.append(Message(id: "answer", role: .assistant, content: "Initial"),
            to: session, recordingLocalPreparation: .init(receipt: firstReceipt, phases: fixture.phases))
        #expect(fixture.store.messages(in: session).first?.recordedLocalPreparationAttempts?.observations.map(\.ordinal) == [1])
        _ = fixture.phases.move(to: .requesting, for: first)
        _ = fixture.phases.move(to: .retrying(attempt: 2, at: Date()), for: first)
        let plan = SessionBusyRetryLogic.RetryPlan(retryCount: 1, sessionID: session,
            assistantMessageID: "answer", messageID: "request")
        let seed = try #require(RecordedLocalPreparationCapture.capture(
            retryCount: 1, retryPlan: plan, retryTurn: first, phases: fixture.phases,
            sessionID: session, assistantID: "answer", messageID: "request"))
        let retry = fixture.phases.begin(sessionID: session, assistantID: "answer", continuing: first)
        let receipt = try #require(seed.observe(turn: retry, phases: fixture.phases))
        var replaced = false, sawAlias = false, fillCalls = 0
        let observer = fixture.store.objectWillChange.sink { _ in
            guard aliasSwap, !replaced else { return }
            replaced = true
            let feed = fixture.store.feeds.removeValue(forKey: session) ?? .init()
            fixture.store.feeds[alias] = feed
            sawAlias = fixture.store.feeds.keys.contains { $0.utf8.elementsEqual(alias.utf8) }
        }
        let applied = fixture.store.updateLiveAssistantReply(for: retry, phases: fixture.phases,
            recordingLocalPreparation: .init(receipt: receipt, phases: fixture.phases)) { row in
                fillCalls += 1
                row.beginRetry(isStreaming: false)
                row.content = "Retried"
            }
        withExtendedLifetime(observer) {}
        #expect(replaced == aliasSwap)
        #expect(sawAlias == aliasSwap)
        #expect(fixture.store.feeds.keys.contains(where: { $0.utf8.elementsEqual(session.utf8) }) == !aliasSwap)
        #expect(fixture.store.feeds.keys.contains(where: { $0.utf8.elementsEqual(alias.utf8) }) == aliasSwap)
        // Canonically equal strings are distinct owners here. Losing the
        // exact feed during publication must reject the entire live mutation,
        // not just the passive observation; the stored row also stays intact.
        #expect(applied == !aliasSwap)
        #expect(fillCalls == (aliasSwap ? 0 : 1))
        let expectedBody = aliasSwap ? "Initial" : "Retried"
        let expected = aliasSwap ? [1] : [1, 2]
        let rows = fixture.store.messages(in: aliasSwap ? alias : session)
        try #require(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.id == "answer" && row.content == expectedBody)
        #expect(row.recordedLocalPreparationAttempts?.observations.map(\.ordinal) == expected)
        let savedRows = fixture.bridge.loadMessages(sessionId: session)
        try #require(savedRows.count == 1)
        let saved = try #require(savedRows.first)
        #expect(saved.id == "answer" && saved.content == expectedBody)
        #expect(saved.recordedLocalPreparationAttempts?.observations.map(\.ordinal) == expected)
    }

    private func storeFixture(session: String) throws -> (store: MessageStore, bridge: DatabaseBridge, phases: TurnPhaseCenter) {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = "/synthetic-local-preparation-write"
        try db.insertProject(id: root, name: "Fixture", path: root)
        try db.insertSession(id: session, projectId: root, title: "Fixture", directory: root)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let phases = TurnPhaseCenter()
        let store = MessageStore(bridge: bridge, historyTurnPhases: phases,
            initialRenderAppearance: (textColor: .black, isLightInterface: true), initialAppTheme: .paper)
        store.currentSessionID = session
        store.feeds[session] = .init()
        return (store, bridge, phases)
    }
}
