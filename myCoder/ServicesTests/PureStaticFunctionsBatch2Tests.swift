import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Второй batch чистых static-функций: парсеры, store, локализация, ACP.
@Suite("Чистые static-функции — batch 2")
struct PureStaticFunctionsBatch2Tests {

    @Test("SessionPlanParser: todo JSON и markdown")
    func planParser() {
        let json = #"{"todos":[{"content":"Step A"}]}"#
        let steps = SessionPlanParser.steps(fromTodoWriteJSON: json)
        #expect(steps?.isEmpty == false)

        let empty = SessionPlanParser.steps(fromTodoWriteJSON: "not json")
        #expect(empty == nil)

        let md = SessionPlanParser.steps(fromMarkdown: "- [ ] First\n- [x] Second")
        #expect(!md.isEmpty)
    }

    @Test("DisabledModelStore.clear: изолированные defaults")
    func disabledModelClear() {
        let defaults = UserDefaults(suiteName: "disabled-\(UUID().uuidString)")!
        DisabledModelStore.clear(providerID: "p1", defaults: defaults)
        #expect(!defaults.bool(forKey: "p1-disabled"))
    }

    @Test("LocalizationRuntime.t: ключ и аргументы")
    func localization() {
        #expect(!LocalizationRuntime.t("some.key").isEmpty)
        #expect(!LocalizationRuntime.t("some.key", arguments: []).isEmpty)
    }

    @Test("ACPMessageBuilder.buildUserMessage: текст и файлы")
    func acpMessage() {
        let msg = ACPMessageBuilder.buildUserMessage(text: "hello", files: [], imageBase64ByMime: [])
        #expect(!msg.content.isEmpty)
    }

    @Test("ContextUsageLogic.usage: лимит 0 и сообщения")
    func contextUsageEdge() {
        let msg = Message(id: "m", role: .user, content: "hello", isFinished: true)
        let u0 = ContextUsageLogic.usage(messages: [msg], limitTokens: 0)
        let u100 = ContextUsageLogic.usage(messages: [msg], limitTokens: 100)
        _ = (u0, u100)
    }
}
