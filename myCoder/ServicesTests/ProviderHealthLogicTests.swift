import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 7.3: состояние провайдера в UI совпадает с последним
/// ответом, а заявленный сброс остаётся только справкой.
@Suite("Здоровье провайдера в UI (книга, п. 7.3)")
struct ProviderHealthLogicTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("free_tier_limit → жёлтый лимит, проверка через 5 минут, заявленный сброс справкой")
    func limitState() {
        let error = DirectChatError.http(status: 429, body: "free_tier_limit [retry-after: 40000]")
        let state = ProviderHealthLogic.classify(error: error, now: now)
        guard case .limited(let until, let claimed) = state else {
            Issue.record("ожидался лимит: \(state)")
            return
        }
        #expect(until == now.addingTimeInterval(5 * 60))
        #expect(claimed != nil, "заявленный сброс сохраняется справкой")
        #expect(ProviderHealthLogic.level(for: state) == .warning)
        let label = ProviderHealthLogic.label(for: state, now: now)
        #expect(label.contains("5:00"))
        #expect(label.contains("not used"))
    }

    @Test("401/403 → ключ не принят; 503 → недоступен; отмена → ok")
    func otherStates() {
        #expect(ProviderHealthLogic.classify(
            error: DirectChatError.http(status: 401, body: ""), now: now) == .keyRejected)
        #expect(ProviderHealthLogic.classify(
            error: DirectChatError.http(status: 403, body: ""), now: now) == .keyRejected)
        if case .unavailable = ProviderHealthLogic.classify(
            error: DirectChatError.http(status: 503, body: ""), now: now) {
            // ожидаемо
        } else {
            Issue.record("503 должен быть недоступностью")
        }
        #expect(ProviderHealthLogic.classify(error: CancellationError(), now: now) == .ok)
    }

    @Test("Точка: серым без данных, зелёная после успеха, красная после отказа")
    func levels() {
        #expect(ProviderHealthLogic.level(for: nil) == .unknown)
        #expect(ProviderHealthLogic.level(for: .ok) == .ok)
        #expect(ProviderHealthLogic.level(for: .keyRejected) == .error)
        #expect(ProviderHealthLogic.level(for: .unavailable(reason: "HTTP 503")) == .error)
    }

    @Test("Обратный отсчёт M:SS не уходит в минус")
    func countdown() {
        #expect(ProviderHealthLogic.countdown(now.addingTimeInterval(299), now) == "4:59")
        #expect(ProviderHealthLogic.countdown(now.addingTimeInterval(-5), now) == "0:00")
    }
}
