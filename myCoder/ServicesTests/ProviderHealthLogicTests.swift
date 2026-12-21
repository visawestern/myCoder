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
    private let dispatch = ContinuousClock.now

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
        let label = ProviderHealthLogic.label(for: state, now: now, language: .english)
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

    @MainActor
    @Test("An explicit 403 quota stays yellow until a fresh success for that provider")
    func forbiddenQuotaHealthProjection() {
        let store = ProviderHealthStore()
        let status = DirectChatError.http(status: 403, body: "free_tier_limit [retry-after: 40000]")
        let state = ProviderHealthLogic.classify(error: status, now: now)
        let until = now.addingTimeInterval(300)
        let claimed = now.addingTimeInterval(40_000)
        #expect(state == .limited(until: until, claimedReset: claimed))
        store.record(ProviderHealthReport(providerID: "B", state: .ok, dispatchedAt: dispatch + .seconds(1)))
        store.record(ProviderHealthReport(providerID: "A", state: state, dispatchedAt: dispatch))
        let a = store.state(for: "A")
        #expect(ProviderHealthLogic.level(for: a) == .warning)
        #expect(ProviderHealthLogic.level(for: store.state(for: "B")) == .ok)
        #expect(ProviderHealthLogic.label(for: a, now: now.addingTimeInterval(1)).contains("4:59"))
        #expect(ProviderHealthLogic.tooltipRefreshDates(for: a, now: now).last == until)
        #expect(ProviderHealthLogic.label(for: a, now: until).contains(
            L.t("Limit reached; awaiting a fresh provider response")))
        store.record(ProviderHealthReport(providerID: "A", state: .ok, dispatchedAt: dispatch + .seconds(300)))
        #expect(ProviderHealthLogic.level(for: store.state(for: "A")) == .ok)
    }

    @Test("403 insufficient scope does not look like quota; 401 stays a credential error")
    func credentialRejectionRemainsDistinct() {
        for body in ["", "insufficient_scope", "insufficient permissions [retry-after: 300]"] {
            let error = DirectChatError.http(status: 403, body: body)
            #expect(ProviderHealthLogic.classify(error: error, now: now) == .keyRejected)
        }
        let unauthorized = DirectChatError.http(status: 401, body: "free_tier_limit")
        #expect(ProviderHealthLogic.classify(error: unauthorized, now: now) == .keyRejected)
    }

    @Test("Structured 403 quota is the same health warning as an HTTP 403 quota")
    func structuredForbiddenQuota() throws {
        let text = "free_tier_limit [retry-after: 40000]"
        for code: JSONValue in [.string("403"), .number(403)] {
            let response = try #require(ProviderError(json: .object(["code": code, "message": .string(text)])))
            let state = ProviderHealthLogic.classify(providerError: response, now: now)
            #expect(state == .limited(until: now.addingTimeInterval(300),
                                      claimedReset: now.addingTimeInterval(40_000)))
            #expect(ProviderHealthLogic.level(for: state) == .warning)
        }
    }

    @Test("Structured credential errors do not become quota warnings")
    func structuredCredentialRejection() throws {
        let responses = [
            ("403", "insufficient_scope [retry-after: 30]"),
            ("401", "free_tier_limit"),
            ("invalid_api_key", "free_tier_limit"),
            ("authentication_error", "free_tier_limit")
        ]
        for (code, text) in responses {
            let response = try #require(ProviderError(json: .object([
                "code": .string(code), "message": .string(text)
            ])))
            #expect(ProviderHealthLogic.classify(providerError: response, now: now) == .keyRejected)
        }
    }

    @Test("Точка: серым без данных, зелёная после успеха, красная после отказа")
    func levels() {
        #expect(ProviderHealthLogic.level(for: nil) == .unknown)
        #expect(ProviderHealthLogic.level(for: .ok) == .ok)
        #expect(ProviderHealthLogic.level(for: .keyRejected) == .error)
        #expect(ProviderHealthLogic.level(for: .unavailable(reason: "HTTP 503")) == .error)
    }

    @Test("The same limited state ticks until the exact deadline, never after")
    func limitedTooltipTicksUntilDeadline() {
        let until = now.addingTimeInterval(2.5)
        let state = ProviderHealthState.limited(until: until, claimedReset: now.addingTimeInterval(1_000))
        let dates = ProviderHealthLogic.tooltipRefreshDates(for: state, now: now)
        #expect(dates == [now, now.addingTimeInterval(1), now.addingTimeInterval(2), until])
        let labels = dates.map { ProviderHealthLogic.label(for: state, now: $0) }
        #expect(zip(labels.dropLast(), ["0:03", "0:02", "0:01"]).allSatisfy { $0.0.contains($0.1) })
        #expect(labels.last?.contains(L.t("Limit reached; awaiting a fresh provider response")) == true)
        #expect(labels.last?.components(separatedBy: " · ").first?.contains("0:00") == false)
        #expect(ProviderHealthLogic.level(for: state) == .warning)
        #expect(ProviderHealthLogic.tooltipRefreshDates(for: state, now: until).isEmpty)
        #expect(ProviderHealthLogic.tooltipRefreshDates(for: state, now: until.addingTimeInterval(1)).isEmpty)
    }

    @Test("Expired cooldown stays yellow and the provider's reported time never becomes a stale countdown")
    func expiredLabelReportsNoFreshAnswer() {
        let until = now.addingTimeInterval(300)
        let claimed = until.addingTimeInterval(8_100)
        let state = ProviderHealthState.limited(until: until, claimedReset: claimed)
        let format = Date.FormatStyle(date: .abbreviated, time: .shortened,
                                      locale: Locale(identifier: AppLanguage.english.localeIdentifier))
        let report = "provider reported reset at " + claimed.formatted(format) + " (not used)"
        let running = ProviderHealthLogic.label(for: state, now: now, language: .english)
        let due = ProviderHealthLogic.label(for: state, now: until, language: .english)
        let afterProviderClaim = ProviderHealthLogic.label(for: state, now: claimed.addingTimeInterval(1), language: .english)
        let waiting = "Limit reached; awaiting a fresh provider response"
        #expect(running == "limit, check in 5:00 · " + report)
        #expect(due == waiting + " · " + report)
        #expect(afterProviderClaim == due)
        #expect(ProviderHealthLogic.level(for: state) == .warning)
        #expect(ProviderHealthLogic.level(for: .ok) == .ok)
        #expect(ProviderHealthLogic.tooltipRefreshDates(for: state, now: until).isEmpty)

        let withoutClaim = ProviderHealthState.limited(until: until, claimedReset: nil)
        #expect(ProviderHealthLogic.label(for: withoutClaim, now: until, language: .english) == waiting)
    }

    @Test("The badge uses its own localization for quota, the reported reset, and recovery")
    func badgeLanguageControlsAllVisibleText() {
        let until = now.addingTimeInterval(300)
        let state = ProviderHealthState.limited(until: until, claimedReset: now.addingTimeInterval(40_000))
        let russian = ProviderHealthLogic.label(for: state, now: now.addingTimeInterval(1), language: .russian)
        let english = ProviderHealthLogic.label(for: state, now: now.addingTimeInterval(1), language: .english)
        #expect(russian.hasPrefix("Лимит, проверка через 4:59 · провайдер указал время сброса: "))
        #expect(russian.hasSuffix(" (не используется)"))
        #expect(english.hasPrefix("limit, check in 4:59 · provider reported reset at "))
        #expect(english.hasSuffix(" (not used)"))
        #expect(ProviderHealthLogic.label(for: state, now: until, language: .russian)
            .hasPrefix("Лимит, ждём нового ответа провайдера"))
        #expect(ProviderHealthLogic.label(for: .ok, language: .russian) == "Работает")
        #expect(ProviderHealthLogic.label(for: .keyRejected, language: .russian) == "Ключ API не принят")
        #expect(ProviderHealthLogic.label(for: .unavailable(reason: "HTTP 503"), language: .russian)
            == "Недоступен: HTTP 503")
        #expect(ProviderHealthLogic.label(for: nil, language: .russian)
            == LocalizationRuntime.t("no recent answer", language: .russian))
    }

    @Test("Provider response labels have Russian translations for normal, limited and unavailable states")
    func statusLabelsAreLocalized() {
        let dictionary = [
            "working": "Работает",
            "limit, check in %@": "Лимит, проверка через %@",
            "Limit reached; awaiting a fresh provider response": "Лимит, ждём нового ответа провайдера",
            "API key rejected": "Ключ API не принят",
            "unavailable: %@": "Недоступен: %@",
        ]
        for (key, expected) in dictionary {
            #expect(LocalizationRuntime.t(key, language: .russian) == expected)
        }
    }

    @Test("Non-limited dots need no polling; the claimed reset does not extend the schedule")
    func noPollingOutsideProviderCooldown() {
        let states: [ProviderHealthState?] = [nil, .ok, .keyRejected, .unavailable(reason: "HTTP 503")]
        #expect(states.allSatisfy { ProviderHealthLogic.tooltipRefreshDates(for: $0, now: now).isEmpty })
        let until = now.addingTimeInterval(ProviderHealthLogic.recheckInterval)
        let claimed = until.addingTimeInterval(86_400)
        let dates = ProviderHealthLogic.tooltipRefreshDates(for: .limited(until: until, claimedReset: claimed), now: now)
        #expect(dates.count == 301)
        #expect(dates.last == until)
    }

    @Test("Обратный отсчёт M:SS не уходит в минус")
    func countdown() {
        #expect(ProviderHealthLogic.countdown(now.addingTimeInterval(299), now) == "4:59")
        #expect(ProviderHealthLogic.countdown(now.addingTimeInterval(-5), now) == "0:00")
    }

    @Test("Запоздалый 429 для A после переключения на B не меняет B; успех A снимает предупреждение")
    func lateAnswerStaysWithItsProvider() {
        let limited = ProviderHealthState.limited(until: now.addingTimeInterval(300), claimedReset: nil)
        let sentToA = ProviderHealthReport(providerID: "A", state: limited, dispatchedAt: dispatch)
        let okFromB = ProviderHealthReport(providerID: "B", state: .ok, dispatchedAt: dispatch + .seconds(1))
        var entries = ProviderHealthRecordLogic.apply(okFromB, to: [:])
        entries = ProviderHealthRecordLogic.apply(sentToA, to: entries)
        #expect(entries["B"] == okFromB)
        #expect(entries["A"]?.state == limited)
        let nextA = ProviderHealthReport(providerID: "A", state: .ok, dispatchedAt: dispatch + .seconds(2))
        entries = ProviderHealthRecordLogic.apply(nextA, to: entries)
        #expect(entries["A"]?.state == .ok)
        #expect(entries["B"] == okFromB)
    }

    @Test("Ответ на более старый запрос не затирает ответ на более новый; пустой id отбрасывается")
    func olderDispatchLoses() {
        let fresh = ProviderHealthReport(providerID: "A", state: .ok, dispatchedAt: dispatch + .seconds(5))
        let stale = ProviderHealthReport(providerID: "A", state: .keyRejected, dispatchedAt: dispatch)
        let entries = ProviderHealthRecordLogic.apply(stale, to: ProviderHealthRecordLogic.apply(fresh, to: [:]))
        #expect(entries["A"] == fresh)
        let sameMoment = ProviderHealthReport(providerID: "A", state: .keyRejected, dispatchedAt: fresh.dispatchedAt)
        #expect(ProviderHealthRecordLogic.accepts(sameMoment, over: fresh), "при равной отправке побеждает пришедший позже")
        let anonymous = ProviderHealthReport(providerID: "", state: .ok, dispatchedAt: dispatch)
        #expect(ProviderHealthRecordLogic.apply(anonymous, to: [:]).isEmpty)
    }

    @MainActor
    @Test("Хранилище: точка A жёлтая после запоздалого 429, у B зелёная; новый успех A — зелёная")
    func storeFollowsLastAnswerPerProvider() {
        let store = ProviderHealthStore()
        let limited = ProviderHealthState.limited(until: now.addingTimeInterval(300), claimedReset: nil)
        store.record(ProviderHealthReport(providerID: "B", state: .ok, dispatchedAt: dispatch + .seconds(1)))
        store.record(ProviderHealthReport(providerID: "A", state: limited, dispatchedAt: dispatch))
        #expect(ProviderHealthLogic.level(for: store.state(for: "A")) == .warning)
        #expect(ProviderHealthLogic.level(for: store.state(for: "B")) == .ok)
        store.record(ProviderHealthReport(providerID: "A", state: .ok, dispatchedAt: dispatch + .seconds(2)))
        store.record(ProviderHealthReport(providerID: "A", state: limited, dispatchedAt: dispatch))
        #expect(ProviderHealthLogic.level(for: store.state(for: "A")) == .ok)
        store.clear()
        store.record(ProviderHealthReport(providerID: "A", state: limited, dispatchedAt: dispatch))
        #expect(ProviderHealthLogic.level(for: store.state(for: "A")) == .warning, "после сброса старый отчёт снова принимается")
    }

    @MainActor
    @Test("A wall-clock adjustment cannot reorder provider responses", arguments: [false, true])
    func latestProviderAnswerIsOrderedByDispatchDespiteClockCorrection(rewind: Bool) {
        let wallA = now
        let wallB = wallA.addingTimeInterval(rewind ? -120 : 120)
        let firstDispatch = dispatch
        let nextDispatch = firstDispatch + .seconds(1)
        let store = ProviderHealthStore()
        let state = ProviderHealthLogic.classify(
            error: DirectChatError.http(status: 429, body: "free_tier_limit [retry-after: 40000]"), now: wallA)
        store.record(.init(providerID: "B", state: .keyRejected, dispatchedAt: firstDispatch))
        store.record(.init(providerID: "A", state: state, dispatchedAt: firstDispatch))
        #expect(ProviderHealthLogic.level(for: store.state(for: "A")) == .warning)
        #expect(ProviderHealthLogic.label(for: store.state(for: "A"), now: wallA.addingTimeInterval(1),
                                          language: .russian).hasPrefix("Лимит, проверка через 4:59"))
        #expect(ProviderHealthLogic.label(for: store.state(for: "A"), now: wallA.addingTimeInterval(300),
                                          language: .russian).hasPrefix("Лимит, ждём нового ответа провайдера"))
        store.record(.init(providerID: "A", state: .ok, dispatchedAt: nextDispatch))
        #expect(ProviderHealthLogic.level(for: store.state(for: "A")) == .ok)
        #expect(ProviderHealthLogic.label(for: store.state(for: "A"), now: wallB, language: .russian) == "Работает")
        store.record(.init(providerID: "A", state: state, dispatchedAt: firstDispatch))
        #expect(store.state(for: "A") == .ok)
        #expect(store.state(for: "B") == .keyRejected)
    }
}
