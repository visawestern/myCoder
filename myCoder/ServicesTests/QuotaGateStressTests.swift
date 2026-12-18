import Foundation
import Testing
@testable import MyCoderServices

/// Книга, п. 4.2, «Как проверить»: 1 000 параллельных операций для
/// `QuotaGate`. Лимит 500 запросов в минуту: из 1 000 одновременных
/// `acquire` проходит ровно 500, остальные получают `blocked`.
@Suite("QuotaGate — 1 000 параллельных acquire (книга 4.2)", .timeLimit(.minutes(1)))
struct QuotaGateStressTests {

    @Test("Ровно лимит из 1000 одновременных запросов, без потерь и двойного счёта")
    func exactlyLimitPasses() async {
        let gate = QuotaGate()
        let limits = QuotaGate.Limits(provider: .init(requestLimit: 500, tokenQuota: 0))
        let now = Date(timeIntervalSince1970: 1_700_000_130)
        let granted = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<1_000 {
                group.addTask {
                    do {
                        try await gate.acquire(providerID: "p", model: "m", apiKey: nil,
                                               limits: limits, tokenEstimate: 1, now: now)
                        return true
                    } catch {
                        return false
                    }
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(granted == 500)
        await #expect(throws: QuotaGate.Error.self) {
            try await gate.acquire(providerID: "p", model: "m", apiKey: nil,
                                   limits: limits, tokenEstimate: 1, now: now)
        }
    }
}
