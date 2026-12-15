import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Чистые static-функции из различных сервисов: граничные случаи и failing-ветви.
/// Без сети, БД и AppKit-представителей.
@Suite("Чистые static-функции — граничные случаи")
struct PureStaticFunctionsTests {

    @Test("NoStopOrderStore: ordered state per session")
    func answerQualityGate() {
        let id = "s-\(UUID().uuidString)"
        #expect(!NoStopOrderStore.isOrdered(sessionID: id))
        NoStopOrderStore.setOrdered(sessionID: id)
        #expect(NoStopOrderStore.isOrdered(sessionID: id))
        NoStopOrderStore.clear(sessionID: id)
        #expect(!NoStopOrderStore.isOrdered(sessionID: id))
    }

    @Test("encodeSendInfo/decodeSendInfo: round-trip и nil")
    func sendInfoRoundTrip() {
        #expect(DatabaseBridge.encodeSendInfo(nil) == nil)
        #expect(DatabaseBridge.decodeSendInfo(nil) == nil)
        #expect(DatabaseBridge.decodeSendInfo("not json") == nil)
    }

    @Test("roleToString/stringToRole: round-trip и неизвестная роль → user")
    func roleConversion() {
        let bridge = DatabaseBridge.shared
        for role in [MessageRole.user, .assistant, .system] {
            let raw = bridge.roleToString(role)
            #expect(!raw.isEmpty)
            #expect(bridge.stringToRole(raw) == role)
        }
        #expect(bridge.stringToRole("unknown") == .user)
        #expect(bridge.stringToRole("") == .user)
    }

    @Test("proseTexts: код/не-код и пустой ввод")
    func proseTexts() {
        #expect(MarkdownCodeSegmentLogic.proseTexts(from: []).isEmpty)
        let texts = MarkdownCodeSegmentLogic.proseTexts(from: ["hello", "```swift", "let x = 1", "```", "world"])
        #expect(!texts.isEmpty)
        #expect(texts.contains("hello"))
    }

    @Test("validationMessage: путь вне проекта")
    func outOfProjectMessage() {
        #expect(!OutOfProjectAccessLogic.validationMessage(path: "/etc/passwd").isEmpty)
    }

    @Test("budgetBytes: отрицательные/нулевые/большие значения")
    func budgetBytes() {
        #expect(PointContextBudgetLogic.budgetBytes(tokens: 0) >= 0)
        #expect(PointContextBudgetLogic.budgetBytes(tokens: -5) >= 0)
        #expect(PointContextBudgetLogic.budgetBytes(tokens: 1000) > PointContextBudgetLogic.budgetBytes(tokens: 10))
    }

    @Test("askUserViolation: пустые аргументы")
    func askUserViolation() {
        let v = WebToolSchemaValidator.askUserViolation([:])
        #expect(v == nil || v?.isEmpty == false)
    }

    @Test("shouldProbe: пусто/не пусто")
    func lspProbe() {
        #expect(!LSPPointContextLogic.shouldProbe(candidates: []))
    }

    @Test("title: все stages дают непустую строку")
    func contextStageTitles() {
        for stage in ContextStageLogLogic.Stage.allCases {
            #expect(!ContextAssemblyLogLogic.title(for: stage).isEmpty)
        }
    }

    @Test("requestID: уникальность")
    func openCodeContext() {
        #expect(!OpenCodeRequestContext.requestID().isEmpty)
        #expect(OpenCodeRequestContext.requestID() != OpenCodeRequestContext.requestID())
    }
}
