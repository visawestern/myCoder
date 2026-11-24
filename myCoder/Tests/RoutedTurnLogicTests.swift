import Foundation
import Testing
@testable import myCoder

/// Чистая логика одного маршрутизированного хода (`RoutedTurnLogic`):
/// агрегация usage, чипы, честные тексты ошибок и review-limit, свёртка
/// результата. Без сети/UI — только журнальные записи.
@Suite("Логика маршрутизированного хода")
struct RoutedTurnLogicTests {

    private func entry(role: ModelRole, provider: String = "p1", model: String = "m1",
                       usage: ModelRoleUsage? = nil, result: String? = nil,
                       error: String? = nil, raw: [String]? = nil,
                       finished: Bool = true) -> TurnRouteJournalEntry {
        TurnRouteJournalEntry(
            id: "\(role.rawValue)-\(provider)",
            role: role,
            assignment: ModelAssignment(providerID: provider, modelID: model),
            startedAt: Date(timeIntervalSince1970: 1_000),
            finishedAt: finished ? Date(timeIntervalSince1970: 1_001) : nil,
            inputArtifacts: [], result: result, usage: usage,
            rawResponses: raw, error: error
        )
    }

    private func report(_ entries: [TurnRouteJournalEntry],
                        final: String? = nil,
                        outcome: TurnRouteOutcome = .completed) -> TurnRouteReport {
        TurnRouteReport(entries: entries, finalText: final, outcome: outcome)
    }

    @Test("aggregateUsage: сумма по узлам и sorted providerID")
    func aggregateUsage() {
        let e1 = entry(role: .planning, provider: "z", usage: ModelRoleUsage(inputTokens: 10, outputTokens: 5))
        let e2 = entry(role: .execution, provider: "a", usage: ModelRoleUsage(inputTokens: 20, outputTokens: 7))
        let usage = RoutedTurnLogic.aggregateUsage(entries: [e1, e2])
        #expect(usage?.promptTokens == 30)
        #expect(usage?.completionTokens == 12)
        #expect(usage?.providerID == "a+z")
        #expect(usage?.modelID.contains("2 nodes") == true)
        #expect(RoutedTurnLogic.aggregateUsage(entries: [entry(role: .planning)]) == nil)
    }

    @Test("chips: завершённые и незавершённые узлы")
    func chips() {
        let done = entry(role: .planning)
        let pending = entry(role: .execution, finished: false)
        let chips = RoutedTurnLogic.chips(entries: [done, pending])
        #expect(chips.count == 2)
        #expect(!chips[0].hasPrefix("⚠️"))
        #expect(chips[1].hasPrefix("⚠️"))
        #expect(chips[0].contains("p1/m1"))
    }

    @Test("failureMessage: называет последний упавший узел")
    func failureMessage() {
        enum E: Error { case boom }
        let failed = entry(role: .review, provider: "p2", model: "m2", error: "review exploded")
        let text = RoutedTurnLogic.failureMessage(entries: [failed], error: E.boom)
        #expect(text.contains("review exploded"))
        #expect(text.contains("p2/m2"))
        #expect(text.contains("No fallback provider"))

        let noFailed = RoutedTurnLogic.failureMessage(entries: [], error: E.boom)
        #expect(noFailed.contains("No fallback provider"))
    }

    @Test("reviewLimitText: findings и последний черновик")
    func reviewLimitText() {
        let review = entry(role: .review, result: "findings text")
        let exec = entry(role: .execution, result: "draft text")
        let r = report([review, exec], outcome: .reviewLimitReached)
        let text = RoutedTurnLogic.reviewLimitText(report: r)
        #expect(text.contains("findings text"))
        #expect(text.contains("draft text"))
        #expect(text.contains("NOT marked complete"))

        let noDraft = RoutedTurnLogic.reviewLimitText(report: report([review]))
        #expect(!noDraft.contains("Last draft"))
    }

    @Test("outcome: completed/cancelled/failed/reviewLimit")
    func outcomeFolding() {
        enum E: Error { case boom }
        let e = entry(role: .planning, raw: ["raw1"])

        let done = RoutedTurnLogic.outcome(report: report([e], final: "answer"), error: nil)
        #expect(done.status == .completed)
        #expect(done.finalText == "answer")
        #expect(done.rawResponses == ["raw1"])

        let cancelled = RoutedTurnLogic.outcome(report: report([e]), error: CancellationError())
        #expect(cancelled.status == .cancelled)
        #expect(cancelled.finalText == nil)

        let failed = RoutedTurnLogic.outcome(report: report([e]), error: E.boom)
        switch failed.status {
        case .failed: break
        default: Issue.record("ожидался статус failed")
        }

        let review = RoutedTurnLogic.outcome(report: report([e], outcome: .reviewLimitReached), error: nil)
        #expect(review.status == .reviewLimitReached)
    }
}
