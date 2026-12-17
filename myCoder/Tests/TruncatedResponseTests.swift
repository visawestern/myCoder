import Foundation
import Testing
@testable import myCoder

/// Live 2026-12-15 (kitani/qwen4-35b): провайдер режет ответ по умолчанию на
/// 1024 токена (`finish_reason: "length"`), хост не читал finish_reason и
/// исполнял обрезанный `write_file` — на диск ложилось ~2.5 КБ вместо файла,
/// а модели уходило «ok: wrote 2633 chars». Тесты фиксируют: причина обрыва
/// читается, обрезанный ответ с вызовом инструмента не исполняется, модель
/// получает объяснение с размером лимита.
@MainActor
@Suite("Обрезанный по лимиту вывода ответ")
struct TruncatedResponseTests {

    /// Реальный хвост ответа из живого чата: блок `tool` оборван посреди content.
    static let truncatedWrite = """
    I need to build it properly in one complete write:

    ```tool
    {"name": "write_file", "args": {"path": "aquarium.html", "content": "<!DOCTYPE html>\\n<html lang=\\"en\\">\\n<head>\\n<style>\\nbody{overflow:hidden}\\n</style>\\n<script>\\nconst T={};\\nT.M4=class{constructor(){this.e=new Float32Array(16);this.e[
    """

    @Test("аккумулятор SSE запоминает finish_reason из последнего чанка")
    func accumulatorCapturesFinishReason() {
        var acc = DirectChatStreamAccumulator()
        _ = acc.ingest(#"data: {"choices":[{"delta":{"content":"abc"},"finish_reason":null}]}"#)
        #expect(acc.finishReason == nil)
        _ = acc.ingest(#"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#)
        #expect(acc.finishReason == "length")
        #expect(acc.result().finishReason == "length")
    }

    @Test("пустой/чужой finish_reason не затирает уже прочитанный")
    func finishReasonNotOverwrittenByNull() {
        var acc = DirectChatStreamAccumulator()
        _ = acc.ingest(#"data: {"choices":[{"delta":{"content":"x"},"finish_reason":"length"}]}"#)
        _ = acc.ingest(#"data: {"choices":[],"usage":{"prompt_tokens":1,"completion_tokens":1024,"total_tokens":1025}}"#)
        #expect(acc.finishReason == "length")
    }

    @Test("ошибка провайдера внутри SSE-потока запоминается текстом")
    func accumulatorCapturesStreamError() {
        var acc = DirectChatStreamAccumulator()
        _ = acc.ingest(#"data: {"error":{"message":"Free tier limit reached","code":"free_tier_limit"}}"#)
        #expect(acc.streamError == "Free tier limit reached")
    }

    @Test("не-SSE ответ: finish_reason берётся из choices[0]")
    func nonStreamingFinishReason() throws {
        let body = #"{"choices":[{"message":{"content":"hi"},"finish_reason":"length"}]}"#
        let result = try #require(DirectChatClient.parseResponse(Data(body.utf8), contextBytes: 0))
        #expect(result.finishReason == "length")
    }

    @Test("length / max_tokens / MAX_TOKENS — обрыв по лимиту; stop, nil, tool_calls — нет")
    func cutDetection() {
        #expect(TruncatedResponseLogic.isCutByOutputLimit(finishReason: "length"))
        #expect(TruncatedResponseLogic.isCutByOutputLimit(finishReason: "max_tokens"))
        #expect(TruncatedResponseLogic.isCutByOutputLimit(finishReason: "MAX_TOKENS"))
        #expect(!TruncatedResponseLogic.isCutByOutputLimit(finishReason: "stop"))
        #expect(!TruncatedResponseLogic.isCutByOutputLimit(finishReason: nil))
        #expect(!TruncatedResponseLogic.isCutByOutputLimit(finishReason: ""))
        #expect(!TruncatedResponseLogic.isCutByOutputLimit(finishReason: "tool_calls"))
    }

    @Test("обрезанный ответ с блоком вызова — вызовы не исполняются")
    func suppressesToolCallsWhenCut() {
        #expect(TruncatedResponseLogic.mustSuppressToolCalls(
            finishReason: "length", response: Self.truncatedWrite))
    }

    @Test("обрезанная проза без вызова — ничего не подавляем (нечего исполнять)")
    func proseCutIsNotSuppressed() {
        #expect(!TruncatedResponseLogic.mustSuppressToolCalls(
            finishReason: "length", response: "Here is a long explanation that got cut"))
    }

    @Test("законченный ответ с вызовом — исполняется как раньше")
    func finishedCallIsNotSuppressed() {
        let ok = "```tool\n{\"name\": \"list_dir\", \"args\": {\"path\": \".\"}}\n```"
        #expect(!TruncatedResponseLogic.mustSuppressToolCalls(finishReason: "stop", response: ok))
        #expect(!TruncatedResponseLogic.mustSuppressToolCalls(finishReason: nil, response: ok))
    }

    @Test("подсказка модели называет лимит токенов и просит писать файл частями")
    func feedbackNamesLimit() {
        let text = TruncatedResponseLogic.modelFeedback(completionTokens: 1024, contentChars: 3043)
        #expect(text.contains("1024"))
        #expect(text.contains("NOT executed"))
        #expect(text.contains("append_file"))
        // ~3043 символа на 1024 токена → безопасная порция заметно меньше.
        #expect(text.contains("2000"))
    }

    @Test("подсказка без usage: лимит неизвестен, порция по длине ответа")
    func feedbackWithoutUsage() {
        let text = TruncatedResponseLogic.modelFeedback(completionTokens: nil, contentChars: 0)
        #expect(!text.contains("nil"))
        #expect(text.contains("NOT executed"))
        #expect(text.contains("1000"))
    }

    @Test("строка для чата/консоли: русская, с лимитом")
    func userNote() {
        let note = TruncatedResponseLogic.userNote(completionTokens: 1024)
        #expect(note.contains("1024"))
    }

    /// Регресс самого бага: обрезанный write без закрывающих кавычки/скобок
    /// детерминированный парсер исполнять НЕ должен даже без finish_reason
    /// (провайдер может его не прислать).
    @Test("парсер не собирает write_file из оборванного JSON")
    func parserRejectsUnterminatedWrite() {
        let calls = WebToolProtocolEmulator.parseToolCalls(from: Self.truncatedWrite)
        #expect(!calls.contains { $0.name == "write_file" })
    }
}
