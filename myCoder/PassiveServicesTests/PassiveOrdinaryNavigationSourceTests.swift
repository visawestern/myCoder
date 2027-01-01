import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderServices

@Suite("Ordinary latest-ten local navigation receipts")
struct PassiveOrdinaryNavigationSourceTests {
    @Test("Actual local lite reads cover ten full mixed-outcome requests lazily, 60 to 100 to 106")
    func exactLongMixedOutcomeNavigation() throws {
        let (db, bridge, source, scope, expectedIDs) = try fixture()
        let opening = try #require(try source.open(scope: scope))
        #expect(opening.interval.rowCount == 106 && opening.interval.userAnchors.count == 10)
        #expect(opening.interval.userAnchors.map(\.id) == (3...12).map { "u\($0)" })
        let initial = bridge.loadMessageTail(sessionId: scope.owner.chatID, take: 60)
        try #require(initial.count == 60)
        let start = 56
        let first = try preceding(source, opening: opening, scope: scope, resident: initial, start: start)
        #expect(first.rowCount == 40 && first.predecessorIDs == Array(expectedIDs[6..<46]))
        let firstPage = prepareLocalPage(bridge, scope: scope, receipt: first)
        #expect(firstPage.fresh.count == 40)
        try checkRejectedPreparedPage(source, opening: opening, scope: scope, receipt: first,
                                      resident: initial, prepared: firstPage, start: start)
        #expect(try source.authorizesOrdinaryPreparedPage(opening: opening, currentScope: scope,
            receipt: first, currentResident: initial, prepared: firstPage, currentWindowStart: start))
        let afterFirst = firstPage.fresh + initial
        #expect(afterFirst.count == 100 && exactIDs(afterFirst.map(\.id), Array(expectedIDs.suffix(100))))

        let second = try preceding(source, opening: opening, scope: scope, resident: afterFirst, start: 16)
        #expect(second.rowCount == 6 && second.predecessorIDs == Array(expectedIDs.prefix(6)))
        let secondPage = prepareLocalPage(bridge, scope: scope, receipt: second)
        #expect(secondPage.fresh.count == 6 && secondPage.hasMore)
        #expect(try source.authorizesOrdinaryPreparedPage(opening: opening, currentScope: scope,
            receipt: second, currentResident: afterFirst, prepared: secondPage, currentWindowStart: 16))
        let afterSecond = secondPage.fresh + afterFirst
        #expect(afterSecond.count == 106 && exactIDs(afterSecond.map(\.id), expectedIDs))
        try checkOutcomes(afterSecond)
        let complete = try #require(try source.prepareOrdinaryNavigation(opening: opening, currentScope: scope,
            residentSuffix: PassiveVisualHistorySource.residentKeys(afterSecond), residentWindowStart: 10))
        guard case .complete(let firstLatest) = complete else {
            Issue.record("The exact latest-ten lower boundary should now be resident")
            return
        }
        #expect(firstLatest == 0 && afterSecond.first?.id == "u3")
        #expect(try db.countMessages(sessionId: scope.owner.chatID) == 116)
        // No new canonical write has occurred in this proof/read sequence.
        #expect(try source.isCurrent(opening: opening, currentScope: scope))
        try db.insertMessage(id: "foreign-late", sessionId: "foreign", role: "assistant", content: "synthetic")
        #expect(try source.prepareOrdinaryNavigation(opening: opening, currentScope: scope,
            residentSuffix: PassiveVisualHistorySource.residentKeys(initial), residentWindowStart: start) == nil)
        #expect(!(try source.authorizesOrdinaryPreparedPage(opening: opening, currentScope: scope,
            receipt: first, currentResident: initial, prepared: firstPage, currentWindowStart: start)))
    }

    @Test("Typed ordinary receipt permits actual local MessageStore pages up to the bounded window, never on denied native admission")
    @MainActor
    func actualOrdinaryStoreGate() async throws {
        let (db, bridge, source, seedScope, expectedIDs) = try fixture(inert: true)
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic writer") })
        let store = MessageStore(streamingWriter: writer, bridge: bridge,
            initialRenderAppearance: (Color(red: 0, green: 0, blue: 0), false), initialAppTheme: .dark)
        store.loadFromDatabase(sessionId: seedScope.owner.chatID, limit: 60)
        store.loadedSessionID = seedScope.owner.chatID
        store.isPinnedToBottom = false
        let probe = GateProbe()
        store.onWillPrependOlder = { probe.stock += 1 }
        let initial = store.messages.map(\.id)
        try #require(initial.count == 60 && store.visibleWindowStart == 56)
        let scope = currentScope(seedScope, store: store)
        let opening = try #require(try source.open(scope: scope))
        let first = try preceding(source, opening: opening, scope: scope, resident: store.messages, start: 56)
        let wrongSize = await store.loadOlderFromDatabaseInBackground(sessionId: scope.owner.chatID,
            pageSize: first.rowCount - 1, ordinaryNavigationReceipt: first, ordinaryNavigationInterval: opening.interval,
            authorizesPreparedPage: { _, _, _ in
                probe.authorized += 1
                return true
            }, beforeVisiblePrepend: { probe.native += 1; return true })
        let missingAuthorizer = await store.loadOlderFromDatabaseInBackground(sessionId: scope.owner.chatID,
            pageSize: first.rowCount, ordinaryNavigationReceipt: first, ordinaryNavigationInterval: opening.interval,
            beforeVisiblePrepend: { probe.native += 1; return true })
        let missingInterval = await store.loadOlderFromDatabaseInBackground(sessionId: scope.owner.chatID,
            pageSize: first.rowCount, ordinaryNavigationReceipt: first, authorizesPreparedPage: { _, _, _ in
                probe.authorized += 1
                return true
            }, beforeVisiblePrepend: { probe.native += 1; return true })
        #expect(!wrongSize && !missingAuthorizer && !missingInterval && probe.authorized == 0 && probe.native == 0 && probe.stock == 0)
        #expect(store.messages.map(\.id) == initial && store.visibleWindowStart == 56)
        let addedFirst = await applyOrdinaryPage(store, source: source, scope: scope, opening: opening,
                                                receipt: first, probe: probe)
        #expect(addedFirst && store.messages.count == 100 && store.visibleWindowStart == 16)
        #expect(exactIDs(store.messages.map(\.id), Array(expectedIDs.suffix(100))))

        let nextScope = currentScope(seedScope, store: store)
        let nextOpening = try #require(try source.open(scope: nextScope))
        let second = try preceding(source, opening: nextOpening, scope: nextScope, resident: store.messages, start: 16)
        try #require(second.rowCount == 6)
        try await rejectSecondStorePage(store, source: source, scope: nextScope, opening: nextOpening,
                                        receipt: second, probe: probe)
        let addedSecond = await applyOrdinaryPage(store, source: source, scope: nextScope, opening: nextOpening,
                                                receipt: second, probe: probe)
        #expect(addedSecond && store.messages.count == 106 && store.visibleWindowStart == 10)
        #expect(exactIDs(store.messages.map(\.id), expectedIDs))
        #expect(probe.authorized == 3 && probe.native == 3 && probe.stock == 0)
        #expect(store.currentSessionID == scope.owner.chatID && !store.isPagingOlder)
        #expect(try db.countMessages(sessionId: scope.owner.chatID) == 116)
    }

    @Test("Actual strict local MessageStore continues 60 to 206 across current presentation revisions")
    @MainActor
    func actualContinuedStoreGate() async throws {
        let (db, bridge, source, seedScope, expectedIDs) = try fixture(inert: true, lastReplyCount: 180)
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic writer") })
        let store = MessageStore(streamingWriter: writer, bridge: bridge,
            initialRenderAppearance: (Color(red: 0, green: 0, blue: 0), false), initialAppTheme: .dark)
        store.loadFromDatabase(sessionId: seedScope.owner.chatID, limit: 60)
        store.loadedSessionID = seedScope.owner.chatID
        store.isPinnedToBottom = false
        let probe = GateProbe()
        store.onWillPrependOlder = { probe.stock += 1 }
        let firstScope = currentScope(seedScope, store: store)
        var currentOpening = try #require(try source.open(scope: firstScope))
        #expect(currentOpening.interval.rowCount == 206 && store.messages.count == 60)
        let initialStart = try #require(store.visibleWindowStart)
        var receipt = try preceding(source, opening: currentOpening, scope: firstScope,
                                    resident: store.messages, start: initialStart)
        for expectedCount in [100, 140, 180, 206] {
            let scope = currentOpening.scope
            let oldCount = store.messages.count
            if oldCount == 140 {
                try await rejectContinuedStorePage(store, source: source, scope: scope, opening: currentOpening,
                                                  receipt: receipt, probe: probe)
            }
            let added = await applyOrdinaryPage(store, source: source, scope: scope, opening: currentOpening,
                                               receipt: receipt, probe: probe)
            try #require(added && store.messages.count == expectedCount)
            #expect(exactIDs(store.messages.map(\.id), Array(expectedIDs.suffix(expectedCount))))
            let nextScope = currentScope(seedScope, store: store)
            let nextStart = try #require(store.visibleWindowStart)
            if expectedCount == 100 {
                try rejectChangedContinuationScope(source, bridge: bridge, opening: currentOpening,
                    receipt: receipt, currentScope: nextScope, resident: store.messages, start: nextStart)
            }
            let next = try #require(try source.resumeOrdinaryNavigation(opening: currentOpening,
                currentScope: nextScope, previousReceipt: receipt,
                residentSuffix: PassiveVisualHistorySource.residentKeys(store.messages),
                residentWindowStart: nextStart))
            #expect(next.opening.scope == nextScope && next.opening.interval.rowCount == 206)
            currentOpening = next.opening
            switch next.plan {
            case .preceding(let nextReceipt):
                receipt = nextReceipt
                #expect(expectedCount < 206)
            case .complete(let firstLatest):
                #expect(expectedCount == 206 && firstLatest == 0)
            }
        }
        #expect(store.visibleWindowStart == 10 && exactIDs(store.messages.map(\.id), expectedIDs))
        #expect(probe.authorized == 5 && probe.native == 5 && probe.stock == 0)
        #expect(!store.isPagingOlder && store.currentSessionID == seedScope.owner.chatID)
        #expect(try db.countMessages(sessionId: seedScope.owner.chatID) == 216)
    }

    @Test("A stale large local frontier is denied, then explicit fresh proof admits one exact real page")
    @MainActor
    func recoverActualStorePage() async throws {
        let (db, bridge, source, seedScope, expectedIDs) = try fixture(inert: true, lastReplyCount: 180)
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic writer") })
        let store = MessageStore(streamingWriter: writer, bridge: bridge,
            initialRenderAppearance: (Color(red: 0, green: 0, blue: 0), false), initialAppTheme: .dark)
        store.loadFromDatabase(sessionId: seedScope.owner.chatID, limit: 60)
        store.loadedSessionID = seedScope.owner.chatID
        store.isPinnedToBottom = false
        let probe = GateProbe()
        store.onWillPrependOlder = { probe.stock += 1 }
        let scope = currentScope(seedScope, store: store)
        let opening = try #require(try source.open(scope: scope))
        let initialStart = try #require(store.visibleWindowStart)
        let first = try preceding(source, opening: opening, scope: scope, resident: store.messages, start: initialStart)
        let addedFirst = await applyOrdinaryPage(store, source: source, scope: scope, opening: opening,
                                                 receipt: first, probe: probe)
        try #require(addedFirst)
        let secondScope = currentScope(seedScope, store: store)
        let secondStart = try #require(store.visibleWindowStart)
        let next = try #require(try source.resumeOrdinaryNavigation(opening: opening, currentScope: secondScope,
            previousReceipt: first, residentSuffix: PassiveVisualHistorySource.residentKeys(store.messages),
            residentWindowStart: secondStart))
        guard case .preceding(let second) = next.plan else {
            Issue.record("Missing actual second receipt before stale recovery")
            return
        }
        let addedSecond = await applyOrdinaryPage(store, source: source, scope: secondScope, opening: next.opening,
                                                  receipt: second, probe: probe)
        try #require(addedSecond && store.messages.count == 140)
        let start = try #require(store.visibleWindowStart)
        let resident = store.messages.map(\.id), keys = PassiveVisualHistorySource.residentKeys(store.messages)
        try db.insertMessage(id: "foreign-epoch-change", sessionId: "foreign", role: "assistant", content: "synthetic")
        let freshScope = currentScope(seedScope, store: store)
        #expect(try source.resumeOrdinaryNavigation(opening: next.opening, currentScope: freshScope,
            previousReceipt: second, residentSuffix: keys, residentWindowStart: start) == nil)
        #expect(store.messages.map(\.id) == resident && store.visibleWindowStart == start)
        let fresh = try #require(try source.open(scope: freshScope))
        let recovered = try #require(try source.recoverOrdinaryNavigation(opening: fresh,
            currentScope: freshScope, residentSuffix: keys, residentWindowStart: start))
        guard case .preceding(let restored) = recovered else {
            Issue.record("Fresh exact large-tail proof must admit a bounded receipt")
            return
        }
        try await rejectContinuedStorePage(store, source: source, scope: freshScope, opening: fresh,
                                          receipt: restored, probe: probe)
        let addedRecovered = await applyOrdinaryPage(store, source: source, scope: freshScope, opening: fresh,
                                                     receipt: restored, probe: probe)
        try #require(addedRecovered)
        #expect(store.messages.count == 180 && exactIDs(store.messages.map(\.id), Array(expectedIDs.suffix(180))))
        #expect(probe.authorized == 4 && probe.native == 4 && probe.stock == 0 && !store.isPagingOlder)
        #expect(try db.countMessages(sessionId: seedScope.owner.chatID) == 216)
    }

    private func rejectChangedContinuationScope(
        _ source: PassiveVisualHistorySource, bridge: DatabaseBridge, opening: PassiveVisualHistorySource.Opening,
        receipt: PassiveVisualHistoryOrdinaryNavigationReceipt, currentScope: PassiveVisualHistoryScope,
        resident: [Message], start: Int
    ) throws {
        let keys = PassiveVisualHistorySource.residentKeys(resident)
        let wrongVisit = PassiveVisualHistoryScope(owner: currentScope.owner, projectRoot: currentScope.projectRoot,
            sessionDirectory: currentScope.sessionDirectory, hydrationVisitID: UUID(),
            sourceRevision: currentScope.sourceRevision)
        let wrongRoot = PassiveVisualHistoryScope(owner: currentScope.owner, projectRoot: "/wrong",
            sessionDirectory: currentScope.sessionDirectory, hydrationVisitID: currentScope.hydrationVisitID,
            sourceRevision: currentScope.sourceRevision)
        let wrongOwner = PassiveVisualHistoryScope(owner: .init(windowID: currentScope.owner.windowID,
            chatID: currentScope.owner.chatID, displayGeneration: UUID()), projectRoot: currentScope.projectRoot,
            sessionDirectory: currentScope.sessionDirectory, hydrationVisitID: currentScope.hydrationVisitID,
            sourceRevision: currentScope.sourceRevision)
        for scope in [wrongVisit, wrongRoot, wrongOwner] {
            #expect(try source.resumeOrdinaryNavigation(opening: opening, currentScope: scope,
                previousReceipt: receipt, residentSuffix: keys, residentWindowStart: start) == nil)
        }
        let other = PassiveVisualHistorySource(sceneID: currentScope.owner.windowID, bridge: bridge)
        #expect(try other.resumeOrdinaryNavigation(opening: opening, currentScope: currentScope,
            previousReceipt: receipt, residentSuffix: keys, residentWindowStart: start) == nil)
    }

    @MainActor
    private func rejectContinuedStorePage(_ store: MessageStore, source: PassiveVisualHistorySource,
                                          scope: PassiveVisualHistoryScope, opening: PassiveVisualHistorySource.Opening,
                                          receipt: PassiveVisualHistoryOrdinaryNavigationReceipt, probe: GateProbe) async throws {
        let ids = store.messages.map(\.id)
        let start = store.visibleWindowStart
        let denied = await applyOrdinaryPage(store, source: source, scope: scope, opening: opening,
                                            receipt: receipt, probe: probe, nativeAccepted: false)
        #expect(!denied && store.messages.map(\.id) == ids && store.visibleWindowStart == start)
        #expect(!store.isPagingOlder && probe.stock == 0)
        #expect(try source.isCurrent(opening: opening, currentScope: scope))
    }

    @MainActor
    private final class GateProbe {
        var authorized = 0
        var native = 0
        var stock = 0
    }

    @MainActor
    private func currentScope(_ seed: PassiveVisualHistoryScope, store: MessageStore) -> PassiveVisualHistoryScope {
        .init(owner: seed.owner, projectRoot: seed.projectRoot, sessionDirectory: seed.sessionDirectory,
              hydrationVisitID: store.partsHydrationVisitID, sourceRevision: UUID())
    }

    @MainActor
    private func applyOrdinaryPage(
        _ store: MessageStore, source: PassiveVisualHistorySource, scope: PassiveVisualHistoryScope,
        opening: PassiveVisualHistorySource.Opening, receipt: PassiveVisualHistoryOrdinaryNavigationReceipt,
        probe: GateProbe, passesTypedReceipt: Bool = true, nativeAccepted: Bool = true
    ) async -> Bool {
        await store.loadOlderFromDatabaseInBackground(sessionId: scope.owner.chatID,
            pageSize: receipt.rowCount, ordinaryNavigationReceipt: passesTypedReceipt ? receipt : nil,
            ordinaryNavigationInterval: passesTypedReceipt ? opening.interval : nil,
            authorizesPreparedPage: { prepared, raw, start in
                let authorized = (try? source.authorizesOrdinaryPreparedPage(opening: opening,
                    currentScope: scope, receipt: receipt, currentResident: raw, prepared: prepared,
                    currentWindowStart: start)) == true
                if authorized { probe.authorized += 1 }
                return authorized
            }, beforeVisiblePrepend: { probe.native += 1; return nativeAccepted })
    }

    @MainActor
    private func rejectSecondStorePage(
        _ store: MessageStore, source: PassiveVisualHistorySource, scope: PassiveVisualHistoryScope,
        opening: PassiveVisualHistorySource.Opening, receipt: PassiveVisualHistoryOrdinaryNavigationReceipt,
        probe: GateProbe
    ) async throws {
        let old = store.messages.map(\.id)
        let omitted = await applyOrdinaryPage(store, source: source, scope: scope, opening: opening,
                                              receipt: receipt, probe: probe, passesTypedReceipt: false)
        #expect(!omitted && probe.authorized == 1 && probe.native == 1 && probe.stock == 0)
        #expect(store.messages.map(\.id) == old && store.visibleWindowStart == 16)
        let denied = await applyOrdinaryPage(store, source: source, scope: scope, opening: opening,
                                             receipt: receipt, probe: probe, nativeAccepted: false)
        #expect(!denied && probe.authorized == 2 && probe.native == 2 && probe.stock == 0)
        #expect(store.messages.map(\.id) == old && store.visibleWindowStart == 16 && !store.isPagingOlder)
        #expect(try source.isCurrent(opening: opening, currentScope: scope))
    }

    private func preceding(_ source: PassiveVisualHistorySource, opening: PassiveVisualHistorySource.Opening,
                           scope: PassiveVisualHistoryScope, resident: [Message], start: Int)
        throws -> PassiveVisualHistoryOrdinaryNavigationReceipt {
        let plan = try #require(try source.prepareOrdinaryNavigation(opening: opening, currentScope: scope,
            residentSuffix: PassiveVisualHistorySource.residentKeys(resident), residentWindowStart: start))
        guard case .preceding(let receipt) = plan else { throw FixtureError.expectedPrecedingPage }
        return receipt
    }

    private enum FixtureError: Error { case expectedPrecedingPage }

    private func prepareLocalPage(_ bridge: DatabaseBridge, scope: PassiveVisualHistoryScope,
                                  receipt: PassiveVisualHistoryOrdinaryNavigationReceipt) -> PreparedOlderPage {
        // These are the ordinary existing local lite rows; never synthesize
        // canonical Message values from the metadata receipt or a preview.
        let start = receipt.residentWindowStart
        let page = bridge.loadOlderPage(sessionId: scope.owner.chatID, beforeIndex: start, pageSize: receipt.rowCount)
        return .init(start: start, fresh: page.messages, hasMore: page.hasMore,
            olderUserMessageCount: bridge.userMessageCountBefore(sessionId: scope.owner.chatID,
                index: max(0, start - page.messages.count)), renderedRows: [:])
    }

    private func checkRejectedPreparedPage(
        _ source: PassiveVisualHistorySource, opening: PassiveVisualHistorySource.Opening,
        scope: PassiveVisualHistoryScope, receipt: PassiveVisualHistoryOrdinaryNavigationReceipt,
        resident: [Message], prepared: PreparedOlderPage, start: Int
    ) throws {
        let wrongOrder = PreparedOlderPage(start: prepared.start, fresh: Array(prepared.fresh.reversed()),
            hasMore: prepared.hasMore, olderUserMessageCount: prepared.olderUserMessageCount, renderedRows: [:])
        #expect(!(try source.authorizesOrdinaryPreparedPage(opening: opening, currentScope: scope,
            receipt: receipt, currentResident: resident, prepared: wrongOrder, currentWindowStart: start)))
        let truncated = PreparedOlderPage(start: prepared.start, fresh: Array(prepared.fresh.dropLast()),
            hasMore: prepared.hasMore, olderUserMessageCount: prepared.olderUserMessageCount, renderedRows: [:])
        #expect(!(try source.authorizesOrdinaryPreparedPage(opening: opening, currentScope: scope,
            receipt: receipt, currentResident: resident, prepared: truncated, currentWindowStart: start)))
        let foreign = PassiveVisualHistoryScope(owner: .init(windowID: scope.owner.windowID,
            chatID: "foreign", displayGeneration: scope.owner.displayGeneration), projectRoot: scope.projectRoot,
            sessionDirectory: scope.sessionDirectory, hydrationVisitID: scope.hydrationVisitID,
            sourceRevision: scope.sourceRevision)
        #expect(try source.prepareOrdinaryNavigation(opening: opening, currentScope: foreign,
            residentSuffix: PassiveVisualHistorySource.residentKeys(resident), residentWindowStart: start) == nil)
        #expect(!(try source.authorizesOrdinaryPreparedPage(opening: opening, currentScope: foreign,
            receipt: receipt, currentResident: resident, prepared: prepared, currentWindowStart: start)))
        let newerVisit = PassiveVisualHistoryScope(owner: scope.owner, projectRoot: scope.projectRoot,
            sessionDirectory: scope.sessionDirectory, hydrationVisitID: UUID(), sourceRevision: scope.sourceRevision)
        #expect(!(try source.authorizesOrdinaryPreparedPage(opening: opening, currentScope: newerVisit,
            receipt: receipt, currentResident: resident, prepared: prepared, currentWindowStart: start)))
    }

    private func checkOutcomes(_ rows: [Message]) throws {
        let failed = try #require(rows.first { $0.id == "u8-a1" })
        let stopped = try #require(rows.first { $0.id == "u9-a1" })
        let unfinished = try #require(rows.first { $0.id == "u12-a79" })
        #expect(failed.content == "synthetic failure")
        #expect(stopped.wasInterrupted)
        #expect(!unfinished.isFinished)
        #expect(rows.filter { $0.id.hasPrefix("u12-a") }.count == 80)
        #expect(rows.contains { $0.id == "u10" } && !rows.contains { $0.id.hasPrefix("u10-a") })
    }

    private func exactIDs(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
    }

    private func fixture(inert: Bool = false, lastReplyCount: Int = 80) throws -> (DatabaseManager, DatabaseBridge, PassiveVisualHistorySource,
                                      PassiveVisualHistoryScope, [String]) {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory)
        let chat = "local-mixed-requests"
        try db.insertProject(id: "fixture", name: "Fixture", path: "/fixture")
        for id in [chat, "foreign"] {
            try db.insertSession(id: id, projectId: "fixture", title: "Synthetic", directory: "/fixture")
        }
        try db.insertMessage(id: "unanchored", sessionId: chat, role: "assistant", content: inert ? "" : "earlier saved text")
        var groups: [[String]] = []
        for i in 0..<13 {
            let request = "u\(i)"
            try db.insertMessage(id: request, sessionId: chat, role: "user", content: inert ? "" : "question")
            var ids = [request]
            let replyCount = i == 12 ? lastReplyCount : (i == 10 ? 0 : 2)
            for j in 0..<replyCount {
                let reply = "\(request)-a\(j)"
                let stopped = i == 9 && j == 1
                let unfinished = i == 12 && j == lastReplyCount - 1
                try db.insertMessage(id: reply, sessionId: chat, role: "assistant",
                    content: inert ? "" : (i == 8 && j == 1 ? "synthetic failure" : "saved answer"),
                    reasoning: inert ? "Synthetic inert reasoning" : (unfinished ? "unfinished saved reasoning" : nil),
                    metadata: !inert && stopped ? "{\"wasInterrupted\":true}" : nil, isFinished: inert || !unfinished)
                ids.append(reply)
            }
            groups.append(ids)
        }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: try OwnedPassiveFixtureDirectory.runnerRoot())
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: "/fixture", sessionDirectory: "/fixture",
                                               hydrationVisitID: UUID(), sourceRevision: UUID())
        return (db, bridge, PassiveVisualHistorySource(sceneID: owner.windowID, bridge: bridge),
                scope, Array(groups.suffix(10).joined()))
    }
}
