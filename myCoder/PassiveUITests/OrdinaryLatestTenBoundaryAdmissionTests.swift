import Foundation
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderStorage
@testable import MyCoderUI

/// The actual ordinary boundary-needs-proof predicate and the real saved
/// SQLite source agree even when an initial tail has exactly ten user IDs.
@MainActor
@Suite("Ordinary latest-ten boundary admission", .serialized, .timeLimit(.minutes(1)))
struct OrdinaryLatestTenBoundaryAdmissionTests {
    enum HistoryCase: String, CaseIterable, Sendable { case ten, eleven, longTen }

    @Test("An eleventh user is required to exclude older unanchored rows; exhausted tail needs no read",
          arguments: HistoryCase.allCases)
    func exactLeadingBoundary(scenario: HistoryCase) throws {
        let userCount = scenario == .eleven ? 11 : 10
        let db = DatabaseManager.createInMemory()
        let connection = try #require(db.db)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("latest-ten-leading-\(UUID().uuidString)")
        let chat = "synthetic-leading"
        try db.insertProject(id: "synthetic", name: "Saved", path: root.path)
        try db.insertSession(id: chat, projectId: "synthetic", title: "Saved", directory: root.path)
        let leadingCount = userCount == 10 ? 6 : 8
        let leadingIDs = (0..<leadingCount).map { "leading-\($0)" }
        var expected = leadingIDs
        for (index, id) in leadingIDs.enumerated() {
            try db.insertMessage(id: id, sessionId: chat,
                role: index.isMultiple(of: 2) ? "system" : "assistant", content: "Saved leading row \(index)")
        }
        for index in 0..<userCount {
            let user = "u\(index)"
            expected.append(user)
            try db.insertMessage(id: user, sessionId: chat, role: "user", content: "Saved user \(index)")
            let replyCount = scenario == .longTen ? (index == 9 ? 152 : 2) : (userCount == 10 ? 5 : 4)
            for reply in 0..<replyCount {
                let id = "\(user)-a\(reply)"
                expected.append(id)
                try db.insertMessage(id: id, sessionId: chat, role: "assistant", content: "Saved answer \(reply)")
            }
        }
        try connection.execute("UPDATE messages SET created_at = 123456")
        try connection.execute("PRAGMA query_only = ON")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: root.path,
            sessionDirectory: root.path, hydrationVisitID: UUID(), sourceRevision: UUID())
        let source = PassiveVisualHistorySource(sceneID: owner.windowID, bridge: bridge)
        let total = bridge.messageCount(sessionId: chat)
        let tail = bridge.loadMessageTail(sessionId: chat, take: 60)
        let start = total - tail.count
        try #require(tail.count == 60 && start > 0)
        #expect(tail.map(\.id) == Array(expected.suffix(60)))
        #expect(tail.filter { $0.role == .user }.count == (scenario == .longTen ? 0 : userCount))
        #expect(PassiveOrdinaryLatestTenNavigation.mayNeedBoundaryProof(
            resident: tail, hasOlderRows: start > 0) == (userCount == 10))
        let plan = try #require(PassiveOrdinaryLatestTenNavigation.prepare(source: source, scope: scope,
            rawKeys: PassiveVisualHistorySource.residentKeys(tail), start: start))
        #expect(plan.opening.interval.userAnchors.count == 10)
        if scenario == .longTen {
            try verifyLongLeadingContinuation(bridge: bridge, source: source, scope: scope,
                opening: plan.opening, navigation: plan.navigation, tail: tail, expected: expected)
        } else if userCount == 10 {
            guard case .preceding(let receipt) = plan.navigation else {
                Issue.record("Ten user anchors must not exclude saved leading rows")
                return
            }
            #expect(plan.opening.interval.lower?.id == leadingIDs.first)
            #expect(receipt.residentWindowStart == leadingIDs.count)
            #expect(receipt.predecessorIDs == leadingIDs)
            let page = try #require(bridge.loadPassiveOrdinaryPredecessorPage(sessionId: chat,
                interval: plan.opening.interval, receipt: receipt))
            let restored = page.messages + tail
            #expect(restored.map(\.id) == expected)
            #expect(page.messages.map(\.role) == [.system, .assistant, .system, .assistant, .system, .assistant])
            #expect(!page.hasMore)
            #expect(!PassiveOrdinaryLatestTenNavigation.mayNeedBoundaryProof(
                resident: restored, hasOlderRows: page.hasMore))
            let full = try #require(PassiveOrdinaryLatestTenNavigation.prepare(source: source, scope: scope,
                rawKeys: PassiveVisualHistorySource.residentKeys(restored), start: 0))
            guard case .complete(let first) = full.navigation else {
                Issue.record("Exact full tail should prove its boundary")
                return
            }
            #expect(first == 0)
        } else {
            guard case .complete(let first) = plan.navigation else {
                Issue.record("Eleven resident user anchors already cover the latest ten")
                return
            }
            #expect(plan.opening.interval.lower?.id == "u1")
            #expect(tail.indices.contains(first) && tail[first].id == "u1")
        }
        #expect(bridge.messageCount(sessionId: chat) == expected.count)
    }
    /// Actual >130 continuation, where exactly ten resident users still have
    /// saved unanchored rows before them. The same predicate used to retain
    /// the ordinary witness must remain true until the last page is proven.
    private func verifyLongLeadingContinuation(bridge: DatabaseBridge, source: PassiveVisualHistorySource,
                                              scope: PassiveVisualHistoryScope,
                                              opening: PassiveVisualHistorySource.Opening,
                                              navigation: PassiveVisualHistoryOrdinaryNavigationPlan,
                                              tail: [Message], expected: [String]) throws {
        var resident = tail
        var currentOpening = opening
        var currentPlan = navigation
        for expectedCount in [100, 140, 180, 186] {
            guard case .preceding(let receipt) = currentPlan else {
                Issue.record("Missing exact long-tail predecessor at \(resident.count)")
                return
            }
            let page = try #require(bridge.loadPassiveOrdinaryPredecessorPage(sessionId: scope.owner.chatID,
                interval: currentOpening.interval, receipt: receipt))
            resident = page.messages + resident
            try #require(resident.count == expectedCount)
            #expect(resident.map(\.id) == Array(expected.suffix(expectedCount)))
            if expectedCount == 180 {
                #expect(resident.filter { $0.role == .user }.count == 10)
                #expect(page.hasMore)
                #expect(PassiveOrdinaryLatestTenNavigation.mayNeedBoundaryProof(
                    resident: resident, hasOlderRows: page.hasMore))
            }
            if expectedCount == 186 {
                #expect(!page.hasMore)
                #expect(!PassiveOrdinaryLatestTenNavigation.mayNeedBoundaryProof(
                    resident: resident, hasOlderRows: page.hasMore))
            }
            let next = try source.resumeOrdinaryNavigation(opening: currentOpening, currentScope: scope,
                previousReceipt: receipt, residentSuffix: PassiveVisualHistorySource.residentKeys(resident),
                residentWindowStart: expected.count - resident.count)
            let resumed = try #require(next)
            currentOpening = resumed.opening
            currentPlan = resumed.plan
        }
        guard case .complete(let first) = currentPlan else {
            Issue.record("Missing exact exhausted long-tail boundary")
            return
        }
        #expect(first == 0)
        #expect(resident.map(\.id) == expected)
    }
}
