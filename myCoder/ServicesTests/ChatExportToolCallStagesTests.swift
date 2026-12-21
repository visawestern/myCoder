import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage

/// Книга, п. 7.5: экспорт одного чата на каждом этапе вызова инструмента —
/// пока пишется текстовый ```tool блок, пока исполняется текстовый или
/// нативный вызов, после завершения и после «Стоп». JSON разбирается
/// строго; состояния различимы, `partialToolCall` есть только у
/// недописанного блока, у законченного хода нет признаков стрима.
@Suite("Экспорт чата: этапы вызова инструмента")
struct ChatExportToolCallStagesTests {
    private let prose = "Пишу файл."
    private let openBlock = "```tool\n{\"name\": \"write_file\", \"args\": {\"path\": \"a.html\", \"content\": \"<h1>"
    private let user = Message(role: .user, content: "Сделай страницу", isFinished: true)

    /// Разобранный экспорт: сырой текст и массив сообщений JSON.
    private struct Exported {
        let raw: String
        let messages: [[String: Any]]
    }

    /// - Input: вариант экспорта и сообщения.
    /// - Output: сырой текст и сообщения JSON.
    /// - What: экспорт и строгий разбор JSON.
    /// - Dependencies: `ChatExportLogic.content`, JSONSerialization.
    private func export(_ variant: ChatExportVariant, _ messages: [Message]) throws -> Exported {
        let raw = try #require(ChatExportLogic.content(
            for: variant, messages: messages, title: "T", exportedAt: Date(timeIntervalSince1970: 0)))
        let root = try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        let messages = try #require(root["messages"] as? [[String: Any]])
        return Exported(raw: raw, messages: messages)
    }

    /// - Input: сообщение ассистента в JSON.
    /// - Output: части `tool_call` полного JSON.
    /// - What: фильтр по типу части.
    /// - Dependencies: нет.
    private func toolParts(_ message: [String: Any]) -> [[String: Any]] {
        ((message["parts"] as? [[String: Any]]) ?? []).filter { $0["type"] as? String == "tool_call" }
    }

    // MARK: - Этапы

    /// Модель ещё пишет текстовый ```tool блок.
    private func writingTextCall() -> Message {
        Message(role: .assistant, content: prose + "\n\n" + openBlock, isStreaming: true,
                parts: [.text(prose + "\n\n" + openBlock)])
    }

    /// - Input: имя, аргументы и callID вызова.
    /// - Output: идущий ход, в котором вызов начат и ещё без результата.
    /// - What: так ход выглядит после события `toolStarted`.
    /// - Dependencies: `Message`.
    private func runningCall(name: String, args: String, callID: String) -> Message {
        Message(role: .assistant, content: prose, isStreaming: true,
                parts: [.text(prose), .toolCall(name: name, args: args, result: nil, callID: callID)])
    }

    /// Исполняется вызов, разобранный из закрытого текстового блока.
    private func runningTextCall() -> Message {
        runningCall(name: "write_file", args: "path=a.html content=<h1>Hi</h1>", callID: "text-call-1")
    }

    /// Исполняется нативный вызов (`tool_calls` провайдера).
    private func runningNativeCall() -> Message {
        runningCall(name: "read_file", args: "path=a.swift", callID: "call_native_1")
    }

    /// Ход закончен: вызов вернул результат.
    private func finishedTurn() -> Message {
        Message(role: .assistant, content: prose + "\n\nГотово.",
                parts: [.text(prose),
                        .toolCall(name: "read_file", args: "path=a.swift", result: "let a = 1", callID: "call_native_1"),
                        .text("Готово.")],
                isFinished: true)
    }

    /// - Input: идущий ход и накопленный текст стрима.
    /// - Output: тот же ход после «Стоп».
    /// - What: вызывает ту же финализацию снимка, что и `ChatPanelView.stopGeneration`.
    /// - Dependencies: `MessageResponseMergeLogic`.
    private func stopped(_ message: Message, streamingText: String = "") -> Message {
        var msg = message
        MessageResponseMergeLogic.finalizeStoppedResponse(&msg, streamingText: streamingText,
                                                          placeholder: "Generation stopped")
        return msg
    }

    // MARK: - Тесты

    @Test("пишется текстовый вызов: streaming, недописанный блок только в partialToolCall")
    func writingTextCallIsStreaming() throws {
        let full = try export(.copyFullJSON, [user, writingTextCall()])
        let assistant = full.messages[1]
        #expect(assistant["state"] as? String == "streaming")
        #expect(assistant["isFinished"] as? Bool == false)
        #expect(assistant["content"] as? String == prose)
        #expect(assistant["partialToolCall"] as? String == openBlock)
        #expect(toolParts(assistant).isEmpty)

        let compact = try export(.saveJSON, [user, writingTextCall()])
        let entry = compact.messages[1]
        #expect(entry["state"] as? String == "streaming")
        #expect(entry["text"] as? String == prose)
        #expect(entry["partialToolCall"] as? String == openBlock)
        #expect(entry["toolCalls"] == nil)
    }

    @Test("исполняется текстовый или нативный вызов: streaming, вызов помечен running")
    func runningCallsAreMarked() throws {
        for message in [runningTextCall(), runningNativeCall()] {
            let full = try export(.copyFullJSON, [user, message])
            let assistant = full.messages[1]
            #expect(assistant["state"] as? String == "streaming")
            #expect(assistant["partialToolCall"] == nil, "вызов уже разобран — недописанного блока нет")
            let call = try #require(toolParts(assistant).first)
            #expect(call["state"] as? String == "running")
            #expect(call["result"] == nil)

            let compact = try export(.saveJSON, [user, message])
            let tools = try #require(compact.messages[1]["toolCalls"] as? [[String: Any]])
            #expect(compact.messages[1]["state"] as? String == "streaming")
            #expect(tools.first?["state"] as? String == "running")
            #expect(tools.first?["result"] == nil)

            let markdown = try #require(ChatExportLogic.content(for: .saveMarkdown, messages: [user, message], title: "T"))
            #expect(markdown.contains("_Status: running_"))
            let html = try #require(ChatExportLogic.content(for: .saveHTML, messages: [user, message], title: "T"))
            #expect(html.contains("Status: running"))
        }
    }

    @Test("аргументы нативного вызова ещё идут: предпросмотр карточки не попадает в экспорт")
    func nativeArgumentsPreviewStaysOut() throws {
        var message = Message(role: .assistant, content: prose, isStreaming: true, parts: [.text(prose)])
        let native = NativeToolCall(id: "call_native_2", name: "write_file",
                                    arguments: #"{"path":"b.swift","content":"PREVIEW-ONLY"#)
        let lines = message.toolProgress.update(text: prose, calls: [native], now: Date(timeIntervalSince1970: 1))
        #expect(lines.isEmpty)
        #expect(!message.toolProgress.cards.isEmpty, "живая карточка вызова есть")

        for variant in [ChatExportVariant.copyFullJSON, .saveJSON] {
            let exported = try export(variant, [user, message])
            #expect(exported.messages[1]["state"] as? String == "streaming")
            #expect(exported.messages[1]["partialToolCall"] == nil)
            #expect(exported.messages[1]["hasIncompleteNativeToolCall"] as? Bool == true)
            #expect(!exported.raw.contains("PREVIEW-ONLY"))
            #expect(!exported.raw.contains("b.swift"))
        }
    }

    @Test("законченный ход: finished, без признаков стрима и незавершённых вызовов")
    func finishedTurnHasNoStreamingSigns() throws {
        for variant in [ChatExportVariant.copyFullJSON, .saveJSON] {
            let exported = try export(variant, [user, finishedTurn()])
            #expect(exported.messages[1]["state"] as? String == "finished")
            for word in ["streaming", "running", "interrupted", "partialToolCall"] {
                #expect(!exported.raw.contains(word), "в экспорте законченного хода нет «\(word)»")
            }
        }
        let full = try export(.copyFullJSON, [user, finishedTurn()])
        #expect(full.messages[1]["isFinished"] as? Bool == true)
        let call = try #require(toolParts(full.messages[1]).first)
        #expect(call["result"] as? String == "let a = 1")
        #expect(call["state"] == nil)
    }

    @Test("«Стоп» во время нативного вызова: ход и вызов interrupted, признака стрима нет")
    func stopDuringNativeCallIsInterrupted() throws {
        let message = stopped(runningNativeCall())
        let full = try export(.copyFullJSON, [user, message])
        let assistant = full.messages[1]
        #expect(assistant["state"] as? String == "interrupted")
        #expect(assistant["isFinished"] as? Bool == true)
        #expect(assistant["partialToolCall"] == nil)
        #expect(toolParts(assistant).first?["state"] as? String == "interrupted")
        #expect(!full.raw.contains("streaming") && !full.raw.contains("running"))

        let compact = try export(.saveJSON, [user, message])
        #expect(compact.messages[1]["state"] as? String == "interrupted")
        let tools = try #require(compact.messages[1]["toolCalls"] as? [[String: Any]])
        #expect(tools.first?["state"] as? String == "interrupted")
        let markdown = try #require(ChatExportLogic.content(for: .saveMarkdown, messages: [user, message], title: "T"))
        #expect(markdown.contains("_Status: interrupted_"))
        let calls = try #require(ChatExportLogic.content(for: .copyCalls, messages: [user, message], title: "T"))
        #expect(calls.contains("Status: interrupted"))
    }

    @Test("«Стоп» во время записи текстового вызова: interrupted, недописанный блок отброшен")
    func stopDuringTextCallDropsUnwrittenBlock() throws {
        // Вызов не начал исполняться; остаётся проза и только метка остановки.
        let streaming = writingTextCall()
        let message = stopped(streaming, streamingText: streaming.content)
        let full = try export(.copyFullJSON, [user, message])
        #expect(full.messages[1]["state"] as? String == "interrupted")
        #expect(toolParts(full.messages[1]).isEmpty)
        #expect(full.messages[1]["isFinished"] as? Bool == true)
        #expect(full.messages[1]["content"] as? String == prose)
        #expect(full.messages[1]["partialToolCall"] == nil)
        #expect(!full.raw.contains("```tool") && !full.raw.contains("streaming"))

        let compact = try export(.saveJSON, [user, message])
        #expect(compact.messages[1]["state"] as? String == "interrupted")
        #expect(compact.messages[1]["text"] as? String == prose)
        #expect(compact.messages[1]["partialToolCall"] == nil)
        #expect(compact.messages[1]["toolCalls"] == nil)
    }

    @Test("После чтения из SQLite текстовый Stop не выдаётся за успешный ответ")
    func textStopRemainsInterruptedAfterLoading() throws {
        let database = DatabaseManager(inMemory: true)
        let bridge = DatabaseBridge(db: database)
        let sessionID = "interrupted-export"
        try database.insertSession(id: sessionID, projectId: ChatSession.standaloneProjectKey,
                                   title: "Export fixture", directory: "")
        let streaming = Message(role: .assistant, content: "", isStreaming: true)
        let response = stopped(streaming, streamingText: prose + "\n\n" + openBlock)
        try #require(bridge.saveMessageReportingFailure(response, sessionId: sessionID))

        let loaded = [bridge.loadMessages(sessionId: sessionID), bridge.loadMessagesFull(sessionId: sessionID)]
        for history in loaded {
            let snapshot = try #require(history.first)
            #expect(snapshot.id == response.id)
            #expect(snapshot.isFinished && !snapshot.isStreaming)
            #expect(snapshot.wasInterrupted)
            for variant in [ChatExportVariant.copyFullJSON, .saveJSON] {
                let exported = try export(variant, [user, snapshot])
                let assistant = exported.messages[1]
                #expect(assistant["state"] as? String == "interrupted")
                #expect(assistant["partialToolCall"] == nil)
                #expect((assistant["content"] as? String ?? assistant["text"] as? String) == prose)
                #expect(!exported.raw.contains("a.html"))
            }
        }
    }

    @Test("Пустой сохранённый результат завершает вызов; одна запись о вызове — нет",
          arguments: [true, false])
    func storedResultControlsHistoricalCallState(hasStoredResult: Bool) throws {
        let message = Message(
            role: .assistant, content: prose,
            parts: [.text(prose), .toolCall(name: "read_file", args: "path=a.swift", result: nil, callID: "c9")],
            isFinished: true,
            toolResultMeta: ["c9": ToolResultMeta(callID: "c9", hasStoredResult: hasStoredResult, length: 0)]
        )
        let expectedTurnState = hasStoredResult ? "finished" : "interrupted"
        let expectedCallState: String? = hasStoredResult ? nil : "interrupted"
        let full = try export(.copyFullJSON, [user, message])
        #expect(full.messages[1]["state"] as? String == expectedTurnState)
        #expect(try #require(toolParts(full.messages[1]).first)["state"] as? String == expectedCallState)
        let compact = try export(.saveJSON, [user, message])
        let calls = try #require(compact.messages[1]["toolCalls"] as? [[String: Any]])
        #expect(compact.messages[1]["state"] as? String == expectedTurnState)
        #expect(try #require(calls.first)["state"] as? String == expectedCallState)
    }

    @Test("четыре этапа дают четыре разных отпечатка экспорта")
    func stagesAreDistinguishable() throws {
        let stages = [writingTextCall(), runningNativeCall(), finishedTurn(), stopped(runningNativeCall())]
        var prints: [String] = []
        for stage in stages {
            let entry = try export(.saveJSON, [user, stage]).messages[1]
            let tools = (entry["toolCalls"] as? [[String: Any]]) ?? []
            let callStates = tools.map { ($0["state"] as? String) ?? "-" }.joined(separator: ",")
            let partial = entry["partialToolCall"] == nil ? "-" : "partial"
            prints.append("\(entry["state"] as? String ?? "?")|\(partial)|\(callStates)")
        }
        #expect(prints == [
            "streaming|partial|",
            "streaming|-|running",
            "finished|-|-",
            "interrupted|-|interrupted"
        ])
        #expect(Set(prints).count == 4)
    }
}
