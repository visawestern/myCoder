import Testing
import Foundation
@testable import MyCoderCore

/// Фаза 2 п.13: полный формат MiniMax — обёртка minimax:tool_call,
/// служебные токены в середине и на обрезанной границе стрима.
@Suite("MiniMax conformance — токены, обёртка, усечения")
struct MiniMaxConformanceTests {

    @Test("полный токен вырезается из текста и reasoning-пути")
    func fullTokenStripped() {
        let text = "Ответ ]<]minimax[>[<tool_call>{\"name\":\"read_file\"}</tool_call>"
        let out = ToolProtocolStripping.stripMiniMaxTokens(text)
        #expect(!out.contains("minimax"))
        #expect(!out.contains("]<]"))
        #expect(out.contains("Ответ"))
    }

    @Test("усечённый токен на границе стрима не протекает")
    func truncatedTokenAtEndStripped() {
        for suffix in ["]<]minimax", "]<]minimax[", "]<]minimax[>", "]<]mini", "]<]"] {
            let text = "Почти готово \(suffix)"
            let out = ToolProtocolStripping.stripMiniMaxTokens(text)
            #expect(!out.contains("minimax"), "хвост \(suffix) утёк: \(out)")
            #expect(!out.contains("]<]"), "хвост \(suffix) утёк: \(out)")
            #expect(out.contains("Почти готово"))
        }
    }

    @Test("голые закрывающие теги content/command вырезаются")
    func bareClosersStripped() {
        let out = ToolProtocolStripping.stripMiniMaxTokens("текст</content> ещё</command> конец")
        #expect(!out.contains("</content>"))
        #expect(!out.contains("</command>"))
        #expect(out.contains("текст"))
        #expect(out.contains("конец"))
    }

    @Test("обычный текст со словом minimax не трогается")
    func plainWordUntouched() {
        let text = "МиниMax и minimax — это компания, а ]<] в коде означает другое"
        let out = ToolProtocolStripping.stripMiniMaxTokens(text)
        #expect(out == text)
    }

    @Test("visibleText убирает обёртку minimax:tool_call и токены")
    func visibleTextStripsWrapper() {
        let text = """
        Смотрю файл ]<]minimax[>[
        <minimax:tool_call><invoke name="read_file"><parameter name="path">a.md</parameter></invoke></minimax:tool_call>
        Готово.
        """
        let visible = ToolProtocolStripping.visibleText(from: text)
        #expect(visible.contains("Смотрю файл"))
        #expect(visible.contains("Готово"))
        #expect(!visible.contains("minimax"))
        #expect(!visible.contains("invoke"))
        #expect(!visible.contains("]<]"))
    }

    @Test("MiniMax invoke-вызов парсится конвейером")
    func minimaxInvokeParses() {
        let text = "<minimax:tool_call><invoke name=\"read_file\"><parameter name=\"path\">a.md</parameter></invoke></minimax:tool_call>"
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.count == 1)
        #expect(WebToolProtocolEmulator.canonicalized(calls[0]).name == "read_file")
        #expect(calls[0].arguments["path"] == "a.md")
    }
}
