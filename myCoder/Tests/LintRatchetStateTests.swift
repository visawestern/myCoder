import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

/// Книга улучшений, п. 9.3: baseline линтера только уменьшается, а политика
/// ратчета задаёт квоту и цель. Числа ведёт `scripts/lint_ratchet.py`.
@Suite("Ратчет долга линтера (книга, п. 9.3)")
struct LintRatchetStateTests {

    private func baselineTotals() throws -> [String: Int] {
        let data = try Data(contentsOf: RepoRoot.url.appendingPathComponent("scripts/lint-baseline.json"))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rules = try #require(root["rules"] as? [String: [String: Int]])
        return rules.mapValues { $0.values.reduce(0, +) }
    }

    private func recordedState() throws -> [String: Any] {
        let data = try Data(contentsOf: RepoRoot.url.appendingPathComponent("docs/lint-ratchet-state.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("Текущий baseline не больше записанного в ратчет")
    func debtDoesNotGrow() throws {
        let baseline = try baselineTotals()
        let recorded = try #require(try recordedState()["totals"] as? [String: Int])
        for (rule, total) in recorded {
            #expect((baseline[rule] ?? 0) <= total,
                    "\(rule): \(baseline[rule] ?? 0) > \(total) — baseline вырос; снизь долг или обоснуй")
        }
    }

    @Test("Политика ратчета задаёт квоту, цель и прогноз")
    func policyIsSet() throws {
        let state = try recordedState()
        #expect((state["weeklyQuota"] as? Int ?? 0) > 0)
        #expect((state["targetFunctionContract"] as? Int ?? .max) < 2_000)
        #expect(state["projectedTargetDate"] as? String != nil)
        #expect(state["recordedAt"] as? String != nil)
    }
}
