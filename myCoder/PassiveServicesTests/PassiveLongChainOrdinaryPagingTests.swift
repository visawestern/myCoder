import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderServices

/// Actual ordinary local loader and explicit older-page calls, not a new
/// passive store, initial ten-turn display, native scroll or model request.
@MainActor
@Suite("Ordinary lazy long structural chain paging")
struct PassiveLongChainOrdinaryPagingTests {
    private struct Expected {
        let id: String
        let role: MessageRole

        var text: String { "Synthetic visible text [\(id)]" }
        var reasoning: String { "Synthetic reasoning [\(id)]" }
        var partIDs: [String] { role == .user ? [id + "-text"] : [id + "-thought", id + "-text"] }
    }

    @Test("An 80-reply final chain and all last ten requests become accessible via two explicit stock pages")
    func latestTenLongChainAcrossOrdinaryPages() async throws {
        let root = try OwnedPassiveFixtureDirectory.absentChild("long-chain-stock-" + UUID().uuidString)
        try #require(!FileManager.default.fileExists(atPath: root.path))
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let scope = "synthetic-long-chain"
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        for chat in [scope, "foreign"] {
            try db.insertSession(id: chat, projectId: "fixture", title: chat, directory: root.path)
        }
        let groups = try fill(db, scope: scope)
        let expected = groups.flatMap { $0 }
        let lastTen = groups.suffix(10).flatMap { $0 }
        try #require(expected.count == 326 && lastTen.count == 126 && groups.last?.count == 81)
        // The test owns this in-memory connection only. No repair, database
        // save, history deletion, provider or system-setting change is allowed.
        let connection = try #require(db.db)
        try connection.execute("UPDATE messages SET created_at = 42")
        try connection.execute("PRAGMA query_only = ON")
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic write") })
        let store = MessageStore(streamingWriter: writer, bridge: bridge,
                                 initialRenderAppearance: (Color(red: 0, green: 0, blue: 0), false), initialAppTheme: .dark)
        store.currentSessionID = scope
        let visit = store.partsHydrationVisitID
        store.isPinnedToBottom = false
        var directHooks = 0
        var stockHooks = 0
        store.onWillPrependOlder = { stockHooks += 1 }
        store.loadFromDatabase(sessionId: scope, limit: ChatWindowLogic.initialTail, deferNavigator: true)
        defer { store.cancelOpeningNavigatorRead() }
        // Opening remains the original sixty-row lazy tail; no implicit older
        // page or expansion reads canonical replies before the user's request.
        #expect(!store.visibleUsesEagerFeedStack && store.visibleTotalMessageCount == expected.count)
        #expect(store.windowStart == 266 && store.hasMoreMessages && !store.hasNewerMessages)
        #expect(directHooks == 0 && stockHooks == 0 && store.messages.first?.role == .assistant)
        expectWindow(store.messages, expected: Array(expected.suffix(60)))
        #expect(!store.messages.contains { $0.id == groups[109][0].id })
        for count in [100, 140] {
            let previous = store.messages.map(\.id)
            let added = await store.loadOlderFromDatabaseInBackground(
                sessionId: scope, pageSize: ChatWindowLogic.pageSize,
                beforeVisiblePrepend: {
                    directHooks += 1
                    #expect(store.messages.map(\.id) == previous)
                    return false
                })
            #expect(added && !store.isPagingOlder)
            expectWindow(store.messages, expected: Array(expected.suffix(count)))
            #expect(Array(store.messages.suffix(previous.count)).map(\.id) == previous)
            #expect(store.windowStart == expected.count - count && store.hasMoreMessages && !store.hasNewerMessages)
            #expect(store.currentSessionID == scope && store.partsHydrationVisitID == visit)
        }
        #expect(directHooks == 2 && stockHooks == 2)
        let visible = store.messages
        let completeStart = try #require(visible.firstIndex { $0.id == lastTen[0].id })
        let actualLatestTen = Array(visible.dropFirst(completeStart))
        expectWindow(actualLatestTen, expected: lastTen)
        #expect(actualLatestTen.filter { $0.role == .user }.map(\.id) == groups.suffix(10).map { $0[0].id })
        // Actual chat display projection retains every visible stored text part,
        // even though its normal reasoning consolidation can move reasoning.
        let display = ChatFeedRenderLogic.snapshot(from: visible)
        let displayStart = try #require(display.messages.firstIndex { $0.id == lastTen[0].id })
        let actualDisplay = Array(display.messages.dropFirst(displayStart))
        #expect(actualDisplay.map(\.id) == lastTen.map(\.id))
        for (message, expectedRow) in zip(actualDisplay, lastTen) {
            let texts = message.parts.compactMap { part -> String? in
                if case .text(let text) = part { return text }
                return nil
            }
            #expect(texts == [expectedRow.text])
        }
        // Existing ordinary on-demand presentation hydration: one previously
        // unloaded older reply, first long-chain reply, and original tail reply.
        // Wrong visit, bridge instance and foreign owner must keep placeholders.
        let viewed = Set([groups[100][1].id, groups[109][1].id, groups[109][80].id])
        try verifyViewedHydration(store: store, bridge: bridge, root: root, scope: scope,
                                  visit: visit, expected: Array(expected.suffix(140)), viewed: viewed)
        let stored = try db.getMessagesBySession(sessionId: scope)
        #expect(stored.map(\.id) == expected.map(\.id) && stored.allSatisfy { $0.content.isEmpty })
        let foreign = try db.getMessagesBySession(sessionId: "foreign")
        #expect(foreign.count == 110 && !visible.contains { $0.id.hasPrefix("foreign-") })
        #expect(db.startupReadReceipt == generation && !FileManager.default.fileExists(atPath: root.path))
    }

    @Test("Actual nonempty older-page prewarm retains each explicit owner theme in the render cache")
    func nonemptyOlderPageUsesExactOwnerTheme() async throws {
        let root = try OwnedPassiveFixtureDirectory.absentChild("older-theme-" + UUID().uuidString)
        let db = DatabaseManager.createInMemory()
        defer { db.disconnectForReset() }
        try #require(db.isInMemory)
        let chat = "synthetic-theme"
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: chat, projectId: "fixture", title: "Synthetic", directory: root.path)
        let text = "Synthetic **owner palette** " + UUID().uuidString
        try db.insertMessage(id: "older", sessionId: chat, role: "assistant", content: text, isFinished: true)
        try db.insertMessage(id: "tail", sessionId: chat, role: "user", content: "Tail", isFinished: true)
        try #require(MarkdownMediaSegmentLogic.proseTexts(from: text) == [text])
        let color = Color.black
        let settings = CodeDisplaySettings()
        for theme in [AppTheme.paper, .lightGlass] {
            let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic write") })
            let store = MessageStore(streamingWriter: writer, bridge: bridge,
                initialRenderAppearance: (color, true), initialAppTheme: theme)
            store.markdownPrewarmCodeSettings = settings
            #expect(store.markdownPrewarmAppTheme == theme)
            store.loadFromDatabase(sessionId: chat, limit: 1)
            try #require(store.messages.map(\.id) == ["tail"])
            let admitted = await store.loadOlderFromDatabaseInBackground(sessionId: chat, pageSize: 1)
            try #require(admitted && store.messages.map(\.id) == ["older", "tail"])
            #expect(store.messages.first?.content == text)
            // No self-seeding before the assertion: the actual prepared older page
            // must already have populated this exact theme's render-cache key.
            let before = MarkdownAttributedStringBuilder.statsSnapshot()
            let hit = MarkdownAttributedStringBuilder.cachedBuildWithKey(text: text, fontSize: 14,
                textColor: color, projectRoot: nil, codeSettings: settings, isLightInterface: true, appThemeOverride: theme)
            let after = MarkdownAttributedStringBuilder.statsSnapshot()
            #expect(hit.key.appTheme == theme && hit.attributed.string.contains("owner palette"))
            #expect(after.cacheHits > before.cacheHits && after.cacheMisses == before.cacheMisses)
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    private func fill(_ db: DatabaseManager, scope: String) throws -> [[Expected]] {
        var groups: [[Expected]] = []
        try db.inTransaction {
            for index in 0..<110 {
                let replies = index < 100 ? 1 : (index == 109 ? 80 : 4)
                let group = [Expected(id: "group-\(index)-user", role: .user)] + (0..<replies).map {
                    Expected(id: "group-\(index)-reply-\($0)", role: .assistant)
                }
                for row in group {
                    // The actual answer/question text lives in typed ordinary
                    // text parts. Empty message-table prose prevents the
                    // Markdown attributed-string background prewarm in tests.
                    try db.insertMessage(id: row.id, sessionId: scope,
                        role: row.role == .user ? "user" : "assistant", content: "", isFinished: true)
                    if row.role == .assistant {
                        try db.insertMessagePart(id: row.id + "-thought", messageId: row.id,
                            type: "reasoning", content: row.reasoning, sequenceOrder: 0)
                    }
                    try db.insertMessagePart(id: row.id + "-text", messageId: row.id,
                        type: "text", content: row.text, sequenceOrder: row.role == .user ? 0 : 1)
                }
                try db.insertMessage(id: "foreign-\(index)", sessionId: "foreign",
                                     role: "user", content: "", isFinished: true)
                groups.append(group)
            }
        }
        return groups
    }

    private func verifyViewedHydration(store: MessageStore, bridge: DatabaseBridge, root: URL,
                                       scope: String, visit: UUID, expected: [Expected],
                                       viewed: Set<String>) throws {
        let otherBridge = DatabaseBridge(db: bridge.db, projectHomeDirectory: root)
        let first = try #require(viewed.sorted().first)
        store.hydrateVisibleMessageParts(messageID: first, sessionID: scope, visitID: UUID(), ownedBy: bridge)
        store.hydrateVisibleMessageParts(messageID: first, sessionID: scope, visitID: visit, ownedBy: otherBridge)
        store.hydrateVisibleMessageParts(messageID: first, sessionID: "foreign", visitID: visit, ownedBy: bridge)
        expectWindow(store.messages, expected: expected)
        for id in viewed.sorted() {
            store.hydrateVisibleMessageParts(messageID: id, sessionID: scope, visitID: visit, ownedBy: bridge)
        }
        // Explicit viewed rows alone now contain their exact persisted heavy
        // reasoning. The other 137 rows remain lite; exact IDs/text/order stay.
        expectWindow(store.messages, expected: expected, hydrated: viewed)
        #expect(store.currentSessionID == scope && store.partsHydrationVisitID == visit)
        #expect(store.windowStart == 186 && !store.isPagingOlder)
    }

    private func expectWindow(_ rows: [Message], expected: [Expected], hydrated: Set<String> = []) {
        #expect(rows.map(\.id) == expected.map(\.id) && Set(rows.map(\.id)).count == rows.count)
        for (row, fixture) in zip(rows, expected) {
            #expect(row.role == fixture.role && row.content.isEmpty && row.isFinished && !row.isStreaming)
            #expect(row.litePartRecordIDs == fixture.partIDs)
            #expect(row.parts.count == fixture.partIDs.count)
            let expectedText = fixture.text
            let actualText = row.parts.compactMap { part -> String? in
                if case .text(let text) = part { return text }
                return nil
            }
            #expect(actualText == [expectedText])
            let reasoning = row.parts.compactMap { part -> String? in
                if case .reasoning(let text) = part { return text }
                return nil
            }
            let expectedReasoning: [String] = fixture.role == .user ? [] : [hydrated.contains(fixture.id) ? fixture.reasoning : ""]
            #expect(reasoning == expectedReasoning)
        }
    }
}
