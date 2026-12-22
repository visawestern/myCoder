import Foundation
import Testing
@testable import MyCoderServices
@testable import MyCoderServicesLogging
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport

/// Книга улучшений, п. 3.4, «Как проверить»: два движка в одном процессе с
/// разными журналами, очередями подтверждений и квотами. Отмена, лимит и
/// запись первого не должны влиять на второй — это и есть смысл переноса
/// сервисов из общих статических экземпляров в `AppEnvironment`.
@MainActor
@Suite("AppEnvironment — два движка независимы (книга 3.4)")
struct AppEnvironmentIndependenceTests {

    @Test("Запись в журнал первого не попадает в журнал второго")
    func journalsAreIndependent() async {
        let first = AppEnvironment()
        let second = AppEnvironment()
        let session = "same-chat"

        await first.console.record(session, "only in first")

        #expect(first.console.store.entries(sessionID: session).map(\.text) == ["only in first"])
        #expect(second.console.store.entries(sessionID: session).isEmpty)
        #expect(first.console.store !== second.console.store)
    }

    @Test("Отмена подтверждений первого не трогает очередь второго")
    func approvalQueuesAreIndependent() async {
        let first = AppEnvironment()
        let second = AppEnvironment()
        let session = "same-chat"
        first.approvals.register(Self.approval("a-1"), sessionID: session, assistantID: "a")
        second.approvals.register(Self.approval("b-1"), sessionID: session, assistantID: "b")

        first.approvals.cancelPending(in: session)

        #expect(first.approvals.pendingApprovals(in: session).isEmpty)
        #expect(second.approvals.pendingApprovals(in: session).map(\.id) == ["b-1"])
        // Вердикт второго по-прежнему доставляется только в его очередь.
        second.approvals.resolve(id: "b-1", approved: true)
        #expect(await second.approvals.awaitVerdict(id: "b-1"))
        #expect(await first.approvals.awaitVerdict(id: "a-1") == false)
    }

    @Test("Исчерпанный лимит первого не блокирует второй")
    func quotasAreIndependent() async throws {
        let first = AppEnvironment()
        let second = AppEnvironment()
        let limits = QuotaGate.Limits(provider: .init(requestLimit: 1, tokenQuota: 0))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        try await first.quotaGate.acquire(providerID: "p", model: "m", apiKey: nil,
                                          limits: limits, tokenEstimate: 1, now: now)

        await #expect(throws: QuotaGate.Error.self) {
            try await first.quotaGate.acquire(providerID: "p", model: "m", apiKey: nil,
                                              limits: limits, tokenEstimate: 1, now: now)
        }
        // Второй считает только свои запросы: первый проходит, второй — уже нет.
        try await second.quotaGate.acquire(providerID: "p", model: "m", apiKey: nil,
                                           limits: limits, tokenEstimate: 1, now: now)
        await #expect(throws: QuotaGate.Error.self) {
            try await second.quotaGate.acquire(providerID: "p", model: "m", apiKey: nil,
                                               limits: limits, tokenEstimate: 1, now: now)
        }
    }

    @Test("Пауза модели первого не делает её недоступной второму")
    func cooldownsAreIndependent() {
        let first = AppEnvironment()
        let second = AppEnvironment()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        first.modelCooldowns.setCooldown("p/m", until: now.addingTimeInterval(600))

        #expect(first.modelCooldowns.cooldown(for: "p/m", now: now) != nil)
        #expect(second.modelCooldowns.cooldown(for: "p/m", now: now) == nil)
    }

    @Test("Выбор спойлера и результаты инструментов не делятся между окружениями")
    func viewStateIsIndependent() {
        let first = AppEnvironment()
        let second = AppEnvironment()

        first.spoilers.setExpanded(true, spoilerID: "thinking-1")

        #expect(first.spoilers.userValue(for: "thinking-1") == true)
        #expect(second.spoilers.userValue(for: "thinking-1") == nil)
        #expect(first.toolResults !== second.toolResults)
        #expect(first.drafts !== second.drafts)
        #expect(first.promptArchive !== second.promptArchive)
    }

    @Test("Same-account windows share provider limits but never share live approvals")
    func sameAccountSharesProviderPolicyOnly() async throws {
        let defaults = TestDefaults("shared-provider-account")
        defer { defaults.removeDomain() }
        let account = AppProviderAccountScope(defaults: defaults)
        let primary = AppEnvironment(providerAccount: account)
        var openingScene: AppEnvironment? = AppEnvironment(providerAccount: account)
        let limits = QuotaGate.Limits(provider: .init(requestLimit: 1, tokenQuota: 0))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let model = InternalModelRef(providerID: "fixture-provider", modelID: "model")
        let key = "fixture-provider/model"
        try await primary.quotaGate.acquire(
            providerID: model.providerID, model: model.modelID, apiKey: nil,
            limits: limits, tokenEstimate: 1, now: now)
        primary.modelCooldowns.setCooldown(key, until: now.addingTimeInterval(60))
        primary.providerHealth.record(.init(providerID: model.providerID, state: .ok, dispatchedAt: .now))
        primary.internalModels.add(model)

        let current = try #require(openingScene?.quotaGate)
        await #expect(throws: QuotaGate.Error.self) {
            try await current.acquire(
                providerID: model.providerID, model: model.modelID, apiKey: nil,
                limits: limits, tokenEstimate: 1, now: now)
        }
        #expect(openingScene?.modelCooldowns.cooldown(for: key, now: now) != nil)
        #expect(openingScene?.providerHealth.state(for: model.providerID) == .ok)
        #expect(openingScene?.internalModels.contains(model) == true)
        primary.approvals.register(Self.approval("primary"), sessionID: "chat", assistantID: "answer")
        openingScene?.approvals.register(Self.approval("secondary"), sessionID: "chat", assistantID: "answer")
        openingScene?.approvals.cancelPending(in: "chat")
        #expect(primary.approvals.pendingApprovals(in: "chat").map(\.id) == ["primary"])
        #expect(openingScene?.approvals.pendingApprovals(in: "chat").isEmpty == true)

        openingScene = nil
        let reopened = AppEnvironment(providerAccount: account)
        let separateEngine = AppEnvironment()
        #expect(reopened.quotaGate === current)
        #expect(reopened.modelCooldowns.cooldown(for: key, now: now) != nil)
        #expect(reopened.approvals.pendingApprovals(in: "chat").isEmpty)
        #expect(separateEngine.quotaGate !== current)
        #expect(separateEngine.modelCooldowns.cooldown(for: key, now: now) == nil)
        #expect(separateEngine.providerHealth.state(for: model.providerID) == nil)
        primary.approvals.cancelPending(in: "chat")
    }

    /// - Input: id подтверждения.
    /// - Output: ожидающее подтверждение записи файла.
    /// - What: фикстура с фиксированной датой.
    /// - Dependencies: `PendingToolApproval`.
    private static func approval(_ id: String) -> PendingToolApproval {
        PendingToolApproval(id: id, callID: "call-\(id)", tool: "write_file",
                            message: "approval", createdAt: Date(timeIntervalSince1970: 0))
    }
}
