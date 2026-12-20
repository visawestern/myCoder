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

    @Test("Запоздалый 429 для A после переключения на B не меняет B; успех A снимает предупреждение")
    func lateAnswerStaysWithItsProvider() {
        let limited = ProviderHealthState.limited(until: now.addingTimeInterval(300), claimedReset: nil)
        let sentToA = ProviderHealthReport(providerID: "A", state: limited, dispatchedAt: now)
        let okFromB = ProviderHealthReport(providerID: "B", state: .ok, dispatchedAt: now.addingTimeInterval(1))
        var entries = ProviderHealthRecordLogic.apply(okFromB, to: [:])
        entries = ProviderHealthRecordLogic.apply(sentToA, to: entries)
        #expect(entries["B"] == okFromB)
        #expect(entries["A"]?.state == limited)
        let nextA = ProviderHealthReport(providerID: "A", state: .ok, dispatchedAt: now.addingTimeInterval(2))
        entries = ProviderHealthRecordLogic.apply(nextA, to: entries)
        #expect(entries["A"]?.state == .ok)
        #expect(entries["B"] == okFromB)
    }

    @Test("Ответ на более старый запрос не затирает ответ на более новый; пустой id отбрасывается")
    func olderDispatchLoses() {
        let fresh = ProviderHealthReport(providerID: "A", state: .ok, dispatchedAt: now.addingTimeInterval(5))
        let stale = ProviderHealthReport(providerID: "A", state: .keyRejected, dispatchedAt: now)
        let entries = ProviderHealthRecordLogic.apply(stale, to: ProviderHealthRecordLogic.apply(fresh, to: [:]))
        #expect(entries["A"] == fresh)
        let sameMoment = ProviderHealthReport(providerID: "A", state: .keyRejected, dispatchedAt: fresh.dispatchedAt)
        #expect(ProviderHealthRecordLogic.accepts(sameMoment, over: fresh), "при равной отправке побеждает пришедший позже")
        let anonymous = ProviderHealthReport(providerID: "", state: .ok, dispatchedAt: now)
        #expect(ProviderHealthRecordLogic.apply(anonymous, to: [:]).isEmpty)
    }

    @MainActor
    @Test("Хранилище: точка A жёлтая после запоздалого 429, у B зелёная; новый успех A — зелёная")
    func storeFollowsLastAnswerPerProvider() {
        let store = ProviderHealthStore()
        let limited = ProviderHealthState.limited(until: now.addingTimeInterval(300), claimedReset: nil)
        store.record(ProviderHealthReport(providerID: "B", state: .ok, dispatchedAt: now.addingTimeInterval(1)))
        store.record(ProviderHealthReport(providerID: "A", state: limited, dispatchedAt: now))
        #expect(ProviderHealthLogic.level(for: store.state(for: "A")) == .warning)
        #expect(ProviderHealthLogic.level(for: store.state(for: "B")) == .ok)
        store.record(ProviderHealthReport(providerID: "A", state: .ok, dispatchedAt: now.addingTimeInterval(2)))
        store.record(ProviderHealthReport(providerID: "A", state: limited, dispatchedAt: now))
        #expect(ProviderHealthLogic.level(for: store.state(for: "A")) == .ok)
        store.clear()
        store.record(ProviderHealthReport(providerID: "A", state: limited, dispatchedAt: now))
        #expect(ProviderHealthLogic.level(for: store.state(for: "A")) == .warning, "после сброса старый отчёт снова принимается")
    }
}
