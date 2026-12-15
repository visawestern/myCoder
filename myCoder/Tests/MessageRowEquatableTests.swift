import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// `.equatable()` строк сообщений (owner report 2026-12-06): чанк стрима
/// одного сообщения не перерисовывает остальные, а любое рендер-значимое
/// изменение внутри строки — перерисовывает именно её.
@Suite("MessageRow Equatable — отпечаток входа строки")
struct MessageRowEquatableTests {

    private func row(_ message: Message) -> MessageRow {
        MessageRow(message: message)
    }

    private func baseMessage() -> Message {
        Message(id: "m1", role: .assistant, content: "ответ")
    }

    @Test("Одинаковые входы равны")
    func identicalInputsEqual() {
        #expect(row(baseMessage()) == row(baseMessage()))
    }

    @Test("Текст изменился — строки не равны")
    func contentChangeNotEqual() {
        var changed = baseMessage()
        changed.content = "другой ответ"
        #expect(row(baseMessage()) != row(changed))
    }

    @Test("Сводка контекста изменилась — не равны")
    func contextSummaryChangeNotEqual() {
        var changed = baseMessage()
        changed.contextSummary = "сводка"
        #expect(row(baseMessage()) != row(changed))
    }

    @Test("Замена картинки тем же количеством — не равны")
    func imageReplacementSameCountNotEqual() {
        let first = ClipboardImage(base64: "AA==")
        let second = ClipboardImage(base64: "BB==")
        var a = baseMessage(); a.attachedImages = [first]
        var b = baseMessage(); b.attachedImages = [second]
        var sameAsA = baseMessage(); sameAsA.attachedImages = [first]
        #expect(row(a) != row(b))
        #expect(row(a) == row(sameAsA))
    }

    @Test("Сырые события тем же количеством, но другие — не равны")
    func rawResponsesSameCountNotEqual() {
        var a = baseMessage(); a.rawResponses = ["one"]
        var b = baseMessage(); b.rawResponses = ["two"]
        #expect(row(a) != row(b))
    }

    @Test("Флаг destructiveness одобрения перевернулся — не равны")
    func approvalDestructiveFlipNotEqual() {
        let calm = PendingToolApproval(id: "a1", callID: "c1", tool: "shell",
                                       message: "ok?", isDestructive: false)
        let destructive = PendingToolApproval(id: "a1", callID: "c1", tool: "shell",
                                              message: "ok?", isDestructive: true)
        var a = baseMessage(); a.pendingApprovals = [calm]
        var b = baseMessage(); b.pendingApprovals = [destructive]
        #expect(row(a) != row(b))
    }

    @Test("Мета результата тула изменилась — не равны")
    func toolResultMetaChangeNotEqual() {
        var changed = baseMessage()
        changed.toolResultMeta = ["c1": ToolResultMeta(callID: "c1", hasStoredResult: true, length: 10)]
        #expect(row(baseMessage()) != row(changed))
    }

    @Test("Смена темы — строки не равны: иначе кэш .equatable() держит старые цвета")
    func themeChangeNotEqual() {
        let dark = MessageRow(message: baseMessage(), theme: .dark)
        let darkAgain = MessageRow(message: baseMessage(), theme: .dark)
        let light = MessageRow(message: baseMessage(), theme: .lightGlass)
        let midnight = MessageRow(message: baseMessage(), theme: .midnight)
        #expect(dark == darkAgain)
        #expect(dark != light)
        #expect(dark != midnight, "даже внутри тёмных тем палитра другая")
    }

    @Test("Подсветка и пара входят в равенство")
    func highlightAndPairMatter() {
        let plain = MessageRow(message: baseMessage(), pairIndex: 3)
        let highlighted = MessageRow(message: baseMessage(), pairIndex: 3, isHighlighted: true)
        let otherPair = MessageRow(message: baseMessage(), pairIndex: 4)
        #expect(plain != highlighted)
        #expect(plain != otherPair)
    }
}
