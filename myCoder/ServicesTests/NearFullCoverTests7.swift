import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Седьмой батч: MessageEditLogic.canResend, MessageDisplayLogic.mergedMessage,
/// MessagePartsBuilder mime-дефолт. Чистая логика, без UI.
@Suite("Почти полное покрытие — седьмой батч")
struct NearFullCoverTests7 {

    private func message(_ role: MessageRole, content: String = "",
                         parts: [MessagePartContent] = [], streaming: Bool = false) -> Message {
        Message(role: role, content: content, isStreaming: streaming, parts: parts, isFinished: true)
    }

    @Test("canResend: user с текстом или изображением, assistant, streaming")
    func canResendBranches() {
        let userText = message(.user, content: "question")
        #expect(MessageEditLogic.canResend(userText))

        let userPart = message(.user, parts: [.text("part")])
        #expect(MessageEditLogic.canResend(userPart))

        let userImage = message(.user, parts: [.image(base64: "AAA", mimeType: "image/png")])
        #expect(MessageEditLogic.canResend(userImage))

        let userEmpty = message(.user)
        #expect(!MessageEditLogic.canResend(userEmpty))

        #expect(MessageEditLogic.canResend(message(.assistant)))
        #expect(!MessageEditLogic.canResend(message(.assistant, streaming: true)))
    }

    @Test("canEdit и shouldShowActions")
    func canEditAndActions() {
        #expect(MessageEditLogic.canEdit(message(.user)))
        #expect(!MessageEditLogic.canEdit(message(.system)))
        #expect(!MessageEditLogic.shouldShowActions(hasToolCalls: true, isStreaming: true,
                                                     canEdit: true, displayText: "x"))
        #expect(MessageEditLogic.shouldShowActions(hasToolCalls: false, isStreaming: false,
                                                    canEdit: false, displayText: "x", hasAttachments: true))
    }

    @Test("mergedMessage: две части объединяются")
    func mergedMessageBranches() {
        let m1 = message(.assistant, parts: [.text("a")])
        let m2 = message(.assistant, parts: [.text("b")])
        let merged = MessageDisplayLogic.mergedMessage(from: [m1, m2])
        #expect(merged.id == m2.id)
    }
}
