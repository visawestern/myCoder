import Testing
import Foundation
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage

@MainActor
@Suite("Session tokens_used / cost_usd aggregation (round 15)")
struct SessionUsageAggregationTests {

    private func makeDB() throws -> DatabaseManager {
        let db = DatabaseManager(inMemory: true)
        try db.insertSession(id: "s1", projectId: "p1", title: "t", directory: "/tmp")
        return db
    }

    private func session(_ db: DatabaseManager) throws -> SessionRecord {
        let list = try db.getSessionsByProject(projectId: "p1")
        return try #require(list.first)
    }

    @Test func sessionTokensUsedSumsMessageTokens() throws {
        let db = try makeDB()
        try db.insertMessage(id: "m1", sessionId: "s1", role: "assistant", content: "a",
            usage: UsageCapture(promptTokens: 100, completionTokens: 50, costUSD: 0.01, modelID: "gpt-4o", providerID: "openai"))
        try db.insertMessage(id: "m2", sessionId: "s1", role: "assistant", content: "b",
            usage: UsageCapture(promptTokens: 200, completionTokens: 100, costUSD: 0.02, modelID: "gpt-4o", providerID: "openai"))

        #expect(try session(db).tokensUsed == 450)
    }

    @Test func sessionCostUsdAccumulatesWhenPresent() throws {
        let db = try makeDB()
        try db.insertMessage(id: "m1", sessionId: "s1", role: "assistant", content: "a",
            usage: UsageCapture(promptTokens: 100, completionTokens: 50, costUSD: 0.01, modelID: "m", providerID: "p"))
        try db.insertMessage(id: "m2", sessionId: "s1", role: "assistant", content: "b",
            usage: UsageCapture(promptTokens: 200, completionTokens: 100, costUSD: 0.02, modelID: "m", providerID: "p"))
        #expect(try session(db).costUsd == 0.03)
    }

    @Test func sessionWithNoUsageMessagesHasZeroTokens() throws {
        let db = try makeDB()
        try db.insertMessage(id: "m1", sessionId: "s1", role: "assistant", content: "hi")
        #expect(try session(db).tokensUsed == 0)
        #expect(try session(db).costUsd == 0.0)
    }

    @Test func updateTokensReflectedInSessionAggregation() throws {
        let db = try makeDB()
        try db.insertMessage(id: "m1", sessionId: "s1", role: "assistant", content: "…")
        #expect(try session(db).tokensUsed == 0)
        try db.updateMessageTokens(id: "m1",
            usage: UsageCapture(promptTokens: 300, completionTokens: 150, costUSD: 0.05, modelID: "claude", providerID: "anthropic"))
        #expect(try session(db).tokensUsed == 450)
        #expect(try session(db).costUsd == 0.05)
    }

    @Test func explicitRecalculationOnEmptySessionStoresZero() throws {
        let db = try makeDB()
        try db.recalculateSessionUsage(id: "s1")
        #expect(try session(db).tokensUsed == 0)
        #expect(try session(db).costUsd == 0)
    }

    @Test func aggregateKeepsIntegerPrecisionAndFiltersSessionAndRole() throws {
        let db = try makeDB()
        let measured = UsageCapture(promptTokens: 4, completionTokens: 2, costUSD: 0.125,
                                    modelID: "fixture", providerID: "fixture")
        try db.insertSession(id: "s2", projectId: "p2", title: "other", directory: "/tmp")
        try db.insertMessage(id: "assistant", sessionId: "s1", role: "assistant", content: "synthetic", usage: measured)
        try db.insertMessage(id: "no-usage", sessionId: "s1", role: "assistant", content: "synthetic")
        try db.insertMessage(id: "user", sessionId: "s1", role: "user", content: "synthetic", usage: measured)
        try db.insertMessage(id: "other-assistant", sessionId: "s2", role: "assistant", content: "synthetic", usage: measured)

        let connection = try #require(db.db)
        // Existing storage allows one token column to be NULL. Use a value that
        // cannot pass through Double precisely to catch an accidental SQLite TOTAL.
        let precise: Int64 = 9_007_199_254_740_993
        try connection.run("UPDATE messages SET prompt_tokens = ? WHERE id = ?", precise, "no-usage")
        try db.recalculateSessionUsage(id: "s1")
        #expect(try session(db).tokensUsed == Int(precise) + 6)
        #expect(try session(db).costUsd == 0.125)
        let neighbors = try db.getSessionsByProject(projectId: "p2")
        let neighbor = try #require(neighbors.first)
        #expect(neighbor.tokensUsed == 6)
        #expect(neighbor.costUsd == 0.125)
    }

    @Test func aggregateUsesOnlyCurrentValuesAfterReplacementAndDeletion() throws {
        let db = try makeDB()
        let first = UsageCapture(promptTokens: 12, completionTokens: 3, costUSD: 0.25,
                                 modelID: "fixture", providerID: "fixture")
        let revised = UsageCapture(promptTokens: 5, completionTokens: 1, costUSD: nil,
                                   modelID: "fixture", providerID: "fixture")
        try db.insertMessage(id: "m1", sessionId: "s1", role: "assistant", content: "before", usage: first)
        try db.insertMessage(id: "m1", sessionId: "s1", role: "assistant", content: "after", usage: revised)
        #expect(try session(db).tokensUsed == 6)
        #expect(try session(db).costUsd == 0)

        try db.insertMessage(id: "m1", sessionId: "s1", role: "assistant", content: "without usage")
        try db.recalculateSessionUsage(id: "s1")
        #expect(try session(db).tokensUsed == 0)
        #expect(try session(db).costUsd == 0)

        try db.insertMessage(id: "m1", sessionId: "s1", role: "assistant", content: "with usage", usage: first)
        try db.deleteMessage(id: "m1")
        try db.recalculateSessionUsage(id: "s1")
        #expect(try session(db).tokensUsed == 0)
        #expect(try session(db).costUsd == 0)
    }
}
