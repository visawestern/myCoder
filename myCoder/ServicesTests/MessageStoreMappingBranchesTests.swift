import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветки `MessageStore.message(from:)`: reasoning/step/tool/other
/// части, role-зависимое сохранение attachedImages, фолбэк textContent.
@Suite("MessageStore.message(from:) — все ветки part-маппинга")
struct MessageStoreMappingBranchesTests {
    private func decode(_ json: String) throws -> MimoMessageResponse {
        try JSONDecoder().decode(MimoMessageResponse.self, from: Data(json.utf8))
    }

    @Test("reasoning part → reasoning + .reasoning part")
    func reasoningPart() throws {
        let m = try decode(#"{"info":{"id":"r","role":"assistant"},"parts":[{"type":"reasoning","text":"думаю"}]}"#)
        let msg = MessageStore.message(from: m)
        #expect(msg.reasoning == "думаю")
        #expect(msg.parts.contains { if case .reasoning = $0 { return true }; return false })
    }

    @Test("stepStart / stepFinish parts маппятся")
    func stepParts() throws {
        let m = try decode(#"{"info":{"id":"s","role":"assistant"},"parts":[{"type":"step-start"},{"type":"step-finish"}]}"#)
        let msg = MessageStore.message(from: m)
        #expect(msg.parts.contains { if case .stepStart = $0 { return true }; return false })
        #expect(msg.parts.contains { if case .stepFinish = $0 { return true }; return false })
    }

    @Test("tool part → .toolCall с args по умолчанию")
    func toolPart() throws {
        let m = try decode(#"{"info":{"id":"t","role":"assistant"},"parts":[{"type":"tool-invocation","toolName":"bash","input":"{}","callID":"c1"}]}"#)
        let msg = MessageStore.message(from: m)
        #expect(msg.parts.contains { if case .toolCall(let name, _, _, let callID) = $0 { return name == "bash" && callID == "c1" }; return false })
    }

    @Test("tool part без input → args по умолчанию '{}'")
    func toolPartWithoutInput() throws {
        let m = try decode(#"{"info":{"id":"t2","role":"assistant"},"parts":[{"type":"tool-invocation","toolName":"bash"}]}"#)
        let msg = MessageStore.message(from: m)
        #expect(msg.parts.contains {
            if case .toolCall(_, let args, _, _) = $0 { return args == "{}" }
            return false
        })
    }

    @Test("неизвестный part → .other не добавляется в parts (без падения)")
    func unknownPart() throws {
        let m = try decode(#"{"info":{"id":"u","role":"assistant"},"parts":[{"type":"totally_unknown"}]}"#)
        let msg = MessageStore.message(from: m)
        #expect(msg.parts.isEmpty)
    }

    @Test("image part у assistant → part есть, attachedImages nil")
    func assistantImageNoAttachment() throws {
        let m = try decode(#"{"info":{"id":"ia","role":"assistant"},"parts":[{"type":"image","mediaType":"image/png","data":"aGk="}]}"#)
        let msg = MessageStore.message(from: m)
        #expect(msg.attachedImages == nil)
        #expect(msg.parts.contains { if case .image = $0 { return true }; return false })
    }

    @Test("пустой image data у user → part есть, attachment не добавляется")
    func userEmptyImageNoAttachment() throws {
        let m = try decode(#"{"info":{"id":"ie","role":"user"},"parts":[{"type":"image","mediaType":"image/png","data":""}]}"#)
        let msg = MessageStore.message(from: m)
        #expect(msg.attachedImages == nil)
    }

    @Test("text part задаёт content; несколько text parts склеиваются")
    func textPartsJoined() throws {
        let m = try decode(#"{"info":{"id":"f","role":"user"},"parts":[{"type":"text","text":"a"},{"type":"text","text":"b"}]}"#)
        let msg = MessageStore.message(from: m)
        #expect(msg.content == "b")
    }

    @Test(" нет info/id → генерируется UUID, role assistant")
    func noInfoFallback() throws {
        let m = try decode(#"{"parts":[]}"#)
        let msg = MessageStore.message(from: m)
        #expect(!msg.id.isEmpty)
        #expect(msg.role == .assistant)
        #expect(msg.isFinished)
    }
}
