import Foundation
import Testing
@testable import myCoder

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
            case .reasoning(let blocks): return "reasoning(\(blocks.count))"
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
}
