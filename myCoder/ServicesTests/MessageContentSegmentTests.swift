import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// The chat must show the agent's turn exactly in the order it happened:
/// reasoning → tool call → reasoning → tool call → answer. Grouping is allowed
/// only for *adjacent* blocks of the same kind (user report 2026-10-29: all
/// reasoning was merged on top and all calls below it, so the train of thought
/// could not be followed).
@MainActor
@Suite("Порядок рассуждений и вызовов инструментов")
struct MessageContentSegmentTests {

    private func kinds(_ segments: [MessageContentSegment]) -> [String] {
        segments.map { segment in
            switch segment {
            case .part(let part):
                if case .text = part { return "text" }
                return "part"
            case .reasoning(_, let blocks): return "reasoning(\(blocks.count))"
            case .toolCalls(let calls): return "tools(\(calls.count))"
            case .approval: return "approval"
            }
        }
    }

    private func tool(_ name: String, callID: String? = nil) -> MessagePartContent {
        .toolCall(name: name, args: "{}", result: "ok", callID: callID ?? name)
    }

    @Test("Рассуждение и тулы чередуются, а не слипаются в два блока")
    func reasoningAndToolsKeepTheirOrder() {
        let parts: [MessagePartContent] = [
            .reasoning("думаю 1"),
            tool("grep"),
            .reasoning("думаю 2"),
            tool("read_file"),
            .text("ответ")
        ]
        #expect(kinds(MessageContentSegment.build(from: parts))
                == ["reasoning(1)", "tools(1)", "reasoning(1)", "tools(1)", "text"])
    }

    @Test("Подряд идущие рассуждения объединяются в один спойлер")
    func adjacentReasoningBlocksMerge() {
        let parts: [MessagePartContent] = [
            .reasoning("часть 1"),
            .reasoning("часть 2"),
            .text("ответ")
        ]
        #expect(kinds(MessageContentSegment.build(from: parts))
                == ["reasoning(2)", "text"])
    }

    @Test("Разделённые рассуждением тулы остаются отдельными панелями")
    func toolsSplitByReasoningStaySeparate() {
        let parts: [MessagePartContent] = [
            tool("grep"),
            tool("grep"),
            .reasoning("между вызовами"),
            tool("read_file")
        ]
        #expect(kinds(MessageContentSegment.build(from: parts))
                == ["tools(2)", "reasoning(1)", "tools(1)"])
    }

    @Test("Подряд идущие тулы группируются в одну панель")
    func adjacentToolsGroup() {
        let parts: [MessagePartContent] = [tool("grep"), tool("read_file"), .text("итог")]
        #expect(kinds(MessageContentSegment.build(from: parts)) == ["tools(2)", "text"])
    }

    @Test("Маршрутные чипы не разрывают группы")
    func routeChipsDoNotBreakGroups() {
        let parts: [MessagePartContent] = [
            .reasoning("думаю"),
            .routeInfo(chips: ["model"]),
            .reasoning("ещё думаю"),
            tool("grep")
        ]
        #expect(kinds(MessageContentSegment.build(from: parts))
                == ["reasoning(2)", "tools(1)"])
    }

    @Test("Одобрение идёт сразу после своего вызова")
    func approvalCardFollowsItsCall() {
        let approval = PendingToolApproval(
            id: "a1",
            callID: "c1",
            tool: "write_file",
            message: "allow?",
            createdAt: Date()
        )
        let parts: [MessagePartContent] = [
            .reasoning("думаю"),
            tool("grep"),
            tool("write_file", callID: "c1"),
            tool("read_file")
        ]
        #expect(kinds(MessageContentSegment.build(from: parts, approvals: [approval]))
                == ["reasoning(1)", "tools(1)", "tools(1)", "approval", "tools(1)"])
    }

    // MARK: - Ленивые результаты тулов (lite-история)

    @Test("Шаг с результатом в хранилище получает hasStoredResult из meta")
    func stepReceivesStoredMeta() {
        let parts: [MessagePartContent] = [
            .toolCall(name: "read", args: "{}", result: nil, callID: "c1"),
        ]
        let meta: [String: ToolResultMeta] = [
            "c1": ToolResultMeta(callID: "c1", hasStoredResult: true, length: 42)
        ]
        let segments = MessageContentSegment.build(from: parts, toolResultMeta: meta)
        guard case .toolCalls(let calls) = segments[0] else {
            Issue.record("ожидался tools-сегмент")
            return
        }
        #expect(calls[0].callID == "c1")
        #expect(calls[0].hasStoredResult)
        #expect(calls[0].result == nil)
    }

    @Test("Без meta шаг не получает hasStoredResult")
    func stepWithoutMetaNoFlag() {
        let parts: [MessagePartContent] = [
            .toolCall(name: "read", args: "{}", result: nil, callID: "c1"),
        ]
        let segments = MessageContentSegment.build(from: parts)
        guard case .toolCalls(let calls) = segments[0] else {
            Issue.record("ожидался tools-сегмент")
            return
        }
        #expect(!calls[0].hasStoredResult)
        #expect(calls[0].callID == "c1")
    }

    @Test("Пустая текстовая часть между вызовами не разрывает группу")
    func emptyTextDoesNotBreakToolGroup() {
        // После перезагрузки чата между вызовами может оказаться пустая
        // текстовая часть (round-trip через БД). В стриминге такой группе
        // достаточно, чтобы ничего не было между вызовами — и после
        // перезагрузки поведение должно быть тем же (owner report
        // 2026-12-03).
        let parts: [MessagePartContent] = [
            tool("listdir"),
            .text("   "),
            tool("todoread"),
            .text(""),
            tool("grep")
        ]
        #expect(kinds(MessageContentSegment.build(from: parts)) == ["tools(3)"])
    }

    @Test("Осмысленный текст между вызовами по-прежнему разделяет группы")
    func realTextStillSplitsToolGroup() {
        let parts: [MessagePartContent] = [
            tool("listdir"),
            .text("Собрал список."),
            tool("grep")
        ]
        #expect(kinds(MessageContentSegment.build(from: parts))
                == ["tools(1)", "text", "tools(1)"])
    }

    @Test("Fence с исполненным вызовом не остаётся пустым CODE-блоком")
    func executedToolFenceNotRenderedAsCode() {
        let fence = "```\n{\"name\": \"list_dir\", \"args\": {\"path\": \".\"}}\n```"
        let parts: [MessagePartContent] = [
            .text(fence),
            tool("list_dir")
        ]
        let built = MessageContentSegment.build(from: parts)
        #expect(kinds(built) == ["tools(1)"])
    }

    @Test("Fence с bare-JSON не рисуется кодом и без tool-части (санитайзер)")
    func unexecutedFenceStaysVisible() {
        // Санитарizer режет bare-JSON вызовы всегда; пустые fence-маркеры
        // после этого убирает removeEmptyFences — пустого CODE не остаётся
        // ни в одном состоянии.
        let fence = "```\n{\"name\": \"list_dir\", \"args\": {\"path\": \".\"}}\n```"
        let parts: [MessagePartContent] = [.text(fence)]
        let built = MessageContentSegment.build(from: parts)
        let rendered = built.compactMap { segment -> String? in
            if case .part(.text(let text)) = segment { return text }
            return nil
        }.joined(separator: "\n")
        #expect(!rendered.contains("```"))
        #expect(MessageContentSanitizerLogic.sanitizedTextPart(fence) == nil)
    }

    // MARK: - Стабильность идентичности при стриминге (owner report 2026-12-06)

    /// Каждый чанк стрима меняет хэш текста; если id сегмента от него
    /// зависит, SwiftUI пересоздаёт вью спойлера на каждом чанке и теряет
    /// `@State` раскрытия — открытый при генерации спойлер сам закрывается.
    @Test("id reasoning-сегмента стабилен при росте текста")
    func reasoningSegmentIDStableDuringGrowth() {
        let before = MessageContentSegment.build(from: [
            .reasoning("Let me think"), .text("ответ")
        ])
        let after = MessageContentSegment.build(from: [
            .reasoning("Let me think about nginx flow control in detail"), .text("ответ")
        ])
        #expect(before.map(\.id) == after.map(\.id))
    }

    @Test("id разных reasoning-групп различаются")
    func reasoningGroupsHaveDistinctIDs() {
        let segments = MessageContentSegment.build(from: [
            .reasoning("первая мысль"),
            tool("grep"),
            .reasoning("вторая мысль")
        ])
        let ids = segments.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    /// Реальный вид утечки из БД (owner report 2026-12-06): текстовая часть
    /// с голым JSON-вызовом и fence-вызовом при живых tool-call частях —
    /// в чате оставались и сырой JSON, и CODE-спойлеры под ним.
    @Test("Голый JSON и fence-вызов в тексте не рендерятся при живых tool-частях")
    func bareAndFencedToolJSONNotRendered() {
        let leak = """
        {"name": "web_search", "args": {"query": "Unpatched Cacti Zero-Day"}}
        ```
        {"name": "web_search", "args": {"query": "VMware vCenter"}}
        ```
        """
        let parts: [MessagePartContent] = [
            .text(leak),
            .toolCall(name: "web_search", args: "{}", result: "ok", callID: "c1")
        ]
        let segments = MessageContentSegment.build(from: parts)
        #expect(kinds(segments) == ["tools(1)"])
        #expect(MessageContentSanitizerLogic.sanitizedTextPart(leak) == nil)
    }

    /// Полная последовательность из БД (seq 11–33, owner report 2026-12-06):
    /// fence-тексты чередуются с realization-тулами; в чате оставались
    /// и голый JSON, и CODE-спойлеры с ним.
    @Test("Реальная последовательность из БД: ни голого JSON, ни CODE-фенсов в сегментах")
    func realDBSequenceLeavesNoRawToolJSON() {
        let parts: [MessagePartContent] = [
            .reasoning("Начну с каталога."),
            .text("```"),
            .text("```\n{\"name\": \"list_dir\", \"args\": {\"path\": \"auditdeck\"}\n```"),
            .toolCall(name: "list_dir", args: "{}", result: "ok", callID: "c1"),
            .text("```\n{\"name\": \"read_file\", \"args\": {\"path\": \"auditdeck/src/poc_info.rs\", \"limit\": 80}\n```"),
            .toolCall(name: "read_file", args: "{}", result: "ok", callID: "c2"),
            .text("```\n{\"name\": \"read_file\", \"args\": {\"path\": \"auditdeck/src/poc/mod.rs\", \"limit\": 120}\n```"),
            .toolCall(name: "read_file", args: "{}", result: "ok", callID: "c3"),
            .text("{\"name\": \"web_search\", \"args\": {\"query\": \"Unpatched Cacti\"}}\n```\n{\"name\": \"web_search\", \"args\": {\"query\": \"VMware\"}}\n```"),
            .text("}"),
            .toolCall(name: "web_search", args: "{}", result: "ok", callID: "c4")
        ]
        let message = Message(id: "real1", role: .assistant, content: "", parts: parts)
        let direct = MessageContentSegment.build(from: parts)
        #expect(kinds(direct) == ["reasoning(1)", "tools(4)"],
                "прямой build: \(kinds(direct))")
        let row = RenderedPairBuilder.buildRow(message: message, projectRoot: nil)
        let rendered = row.contentSegments.flatMap { segment -> [String] in
            switch segment {
            case .part(.text(let text)): return [text]
            default: return []
            }
        }.joined(separator: "\n")
        #expect(!rendered.contains("\"name\""), "сырой JSON вызова утёк в рендер: \(rendered.prefix(200))")
        #expect(!rendered.contains("```"), "fence с вызовом утёк в рендер")
        #expect(kinds(row.contentSegments) == ["reasoning(1)", "tools(4)"])
    }

    @Test("id tool-сегмента стабилен при росте аргументов без callID")
    func toolSegmentIDStableWhileArgsGrow() {
        let before = MessageContentSegment.build(from: [
            .toolCall(name: "web_search", args: "{\"query\": \"nge\"", result: nil, callID: nil)
        ])
        let after = MessageContentSegment.build(from: [
            .toolCall(name: "web_search", args: "{\"query\": \"nginx2root CVE\"}", result: nil, callID: nil)
        ])
        #expect(before.map(\.id) == after.map(\.id))
    }

    // MARK: - Фоновый вывод закрыт по умолчанию (owner 2026-12-12)

    /// Завершение фоновой задачи — пассивный отчёт: даже между живыми
    /// вызовами он обязан быть отдельным спойлером и не наследовать
    /// раскрытие активной группы, иначе весь вывод фона вываливается в чат.
    @Test("Завершение фона — отдельный закрытый спойлер, не часть активной группы")
    func backgroundCompletionIsIsolatedAndCollapsed() {
        var task = BackgroundCommandTask(
            id: "bg-1", command: "tail -f app.log", workingDirectory: "/tmp")
        task.output = "line 1"
        task.exitCode = 0
        let completion = BackgroundCommandLogic.completionPart(for: task)
        let pending = MessagePartContent.toolCall(
            name: "run_command",
            args: #"{"command":"xcodebuild"}"#,
            result: nil,
            callID: "call-pending"
        )
        let after = tool("read_file", callID: "call-after")

        let segments = MessageContentSegment.build(from: [pending, completion, after])
        #expect(kinds(segments) == ["tools(1)", "tools(1)", "tools(1)"])

        guard segments.count == 3, case .toolCalls(let steps) = segments[1] else {
            Issue.record("ожидался отдельный tools-сегмент завершения фона")
            return
        }
        #expect(steps.count == 1)
        #expect(steps[0].result?.contains("line 1") == true)
        #expect(!ToolCallInspectorLogic.isActive(isLive: true, steps: steps),
                "завершённый фон обязан быть закрыт даже во время живого хода")
    }

    @Test("Завершение фона не приклеивается к предыдущему тулу")
    func backgroundCompletionDoesNotJoinPreviousGroup() {
        var task = BackgroundCommandTask(
            id: "bg-2", command: "npm run dev", workingDirectory: "/tmp")
        task.output = "ready"
        task.exitCode = 0
        let completion = BackgroundCommandLogic.completionPart(for: task)
        let segments = MessageContentSegment.build(from: [tool("grep"), completion, .text("итог")])
        #expect(kinds(segments) == ["tools(1)", "tools(1)", "text"])
    }
}
