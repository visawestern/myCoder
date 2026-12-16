import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Спойлер сборки контекста в чате: часть сообщения, персистенция,
/// сегментация, сравнение строк и сохранение при перезаписи таймлайна.
@MainActor
@Suite("Сборка контекста — часть сообщения и спойлер в чате")
struct ContextAssemblyChatPartTests {

    private func sampleReport() -> ContextAssemblyReport {
        ContextAssemblyReport(
            entries: [
                ContextAssemblyReport.Entry(
                    id: "11111111-1111-1111-1111-111111111111",
                    key: ContextAssemblyLogLogic.requestKey,
                    title: "Запрос и история",
                    request: "сделай кнопку",
                    processing: "Фиксирую запрос",
                    result: "Запрос зафиксирован",
                    status: .done,
                    durationMilliseconds: 5
                ),
                ContextAssemblyReport.Entry(
                    id: "22222222-2222-2222-2222-222222222222",
                    key: ContextAssemblyLogLogic.filesKey,
                    title: "Чтение файлов",
                    request: "Бюджет: 12000",
                    processing: "Читаю файлы проекта",
                    result: "Файлов: 1",
                    status: .warning,
                    durationMilliseconds: 240
                )
            ],
            summary: "1 файл · 2 стадии",
            durationMilliseconds: 250
        )
    }

    @Test("report(from:) сохраняет записи, статусы, длительность и сводку")
    func reportFromLog() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let log = ContextAssemblyLogLogic.Log(
            entries: [
                ContextAssemblyLogLogic.Entry(
                    key: ContextAssemblyLogLogic.filesKey,
                    title: "Чтение файлов",
                    request: "req",
                    processing: "proc",
                    result: "Файлов: 2",
                    status: .done,
                    startedAt: start,
                    finishedAt: start.addingTimeInterval(0.25)
                )
            ],
            isRunning: false,
            startedAt: start,
            finishedAt: start.addingTimeInterval(0.5),
            summary: "итог"
        )

        let report = ContextAssemblyLogLogic.report(from: log)
        #expect(report.summary == "итог")
        #expect(report.durationMilliseconds == 500)
        #expect(report.entries.count == 1)
        guard let entry = report.entries.first else {
            Issue.record("expected one report entry")
            return
        }
        #expect(entry.title == "Чтение файлов")
        #expect(entry.request == "req")
        #expect(entry.processing == "proc")
        #expect(entry.result == "Файлов: 2")
        #expect(entry.status == .done)
        #expect(entry.durationMilliseconds == 250)
        #expect(entry.id == log.entries[0].id.uuidString)
    }

    @Test("displayEntries(from:) восстанавливает строки журнала с id и длительностью")
    func displayEntries() throws {
        let report = sampleReport()
        let entries = ContextAssemblyLogLogic.displayEntries(from: report)
        #expect(entries.count == 2)
        #expect(entries[0].id.uuidString.lowercased() == report.entries[0].id)
        #expect(entries[0].durationMilliseconds == 5)
        #expect(entries[1].durationMilliseconds == 240)
        #expect(entries[1].status == .warning)
    }

    @Test("upsertContextAssemblyPart ставит спойлер первым и заменяет старый")
    func upsertPart() {
        var parts: [MessagePartContent] = [.text("ответ")]
        let first = sampleReport()
        MessageResponseMergeLogic.upsertContextAssemblyPart(&parts, report: first)
        #expect(parts.count == 2)
        if case .contextAssembly(let report) = parts[0] {
            #expect(report == first)
        } else {
            Issue.record("expected contextAssembly at index 0")
        }

        var changed = first
        changed.summary = "новый итог"
        MessageResponseMergeLogic.upsertContextAssemblyPart(&parts, report: changed)
        #expect(parts.count == 2)
        if case .contextAssembly(let report) = parts[0] {
            #expect(report.summary == "новый итог")
        } else {
            Issue.record("expected replaced contextAssembly at index 0")
        }
        if case .text(let text) = parts[1] {
            #expect(text == "ответ")
        } else {
            Issue.record("expected text part after contextAssembly")
        }
    }

    @Test("preservingContextAssemblyParts сохраняет спойлер при перезаписи таймлайна")
    func preservePart() {
        let report = sampleReport()
        let existing: [MessagePartContent] = [
            .contextAssembly(report),
            .text("старый ответ")
        ]
        let replacement: [MessagePartContent] = [
            .toolCall(name: "read_file", args: "{}", result: "ok", callID: "c1"),
            .text("новый ответ")
        ]
        let merged = MessageResponseMergeLogic.preservingContextAssemblyParts(
            from: existing,
            into: replacement
        )
        #expect(merged.count == 3)
        if case .contextAssembly(let kept) = merged[0] {
            #expect(kept == report)
        } else {
            Issue.record("expected preserved contextAssembly at index 0")
        }
        if case .toolCall(let name, _, _, _) = merged[1] {
            #expect(name == "read_file")
        } else {
            Issue.record("expected toolCall at index 1")
        }
        if case .text(let text) = merged[2] {
            #expect(text == "новый ответ")
        } else {
            Issue.record("expected text at index 2")
        }

        // Если новая замена уже содержит отчёт, дубль не добавляется.
        let selfContained: [MessagePartContent] = [.contextAssembly(report), .text("итог")]
        let noDup = MessageResponseMergeLogic.preservingContextAssemblyParts(
            from: existing,
            into: selfContained
        )
        #expect(noDup.count == 2)
    }

    @Test("MessageContentSegment показывает часть сборки контекста в потоке")
    func segmentKeepsPart() throws {
        let report = sampleReport()
        let segments = MessageContentSegment.build(from: [
            .contextAssembly(report),
            .text("ответ")
        ])
        #expect(segments.count == 2)
        guard case .part(.contextAssembly(let parsed)) = segments[0] else {
            Issue.record("expected contextAssembly part segment")
            return
        }
        #expect(parsed == report)
    }

    @Test("MessageRenderEquality различает разные отчёты сборки")
    func equality() {
        var a = sampleReport()
        let b = sampleReport()
        #expect(MessageRenderEquality.samePart(.contextAssembly(a), .contextAssembly(b)))
        a.summary = "другой итог"
        #expect(!MessageRenderEquality.samePart(.contextAssembly(a), .contextAssembly(b)))
    }

    @Test("saveMessage → loadMessages/loadMessagesFull: context_assembly переживает roundtrip")
    func persistenceRoundTrip() throws {
        let projectURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-ctx-part-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true)
        let projectPath = projectURL.path
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }

        let sessionID = "ctx-part-\(UUID().uuidString)"
        DatabaseBridge.shared.createSession(
            id: sessionID, projectId: projectPath, title: "Chat", directory: projectPath)

        let report = sampleReport()
        DatabaseBridge.shared.saveMessage(
            Message(
                id: "msg-ctx",
                role: .assistant,
                content: "answer",
                parts: [.contextAssembly(report), .text("answer")],
                isFinished: true
            ),
            sessionId: sessionID
        )

        let lite = try #require(DatabaseBridge.shared.loadMessages(sessionId: sessionID).first)
        #expect(lite.parts.count == 2)
        if case .contextAssembly(let parsed) = lite.parts[0] {
            #expect(parsed == report)
        } else {
            Issue.record("expected contextAssembly in lite load")
        }

        let full = try #require(DatabaseBridge.shared.loadMessagesFull(sessionId: sessionID).first)
        if case .contextAssembly(let parsed) = full.parts[0] {
            #expect(parsed == report)
        } else {
            Issue.record("expected contextAssembly in full load")
        }
    }

    @Test("Отправка прикрепляет отчёт о сборке к ответу, а обновления таймлайна его сохраняют")
    func wiring() throws {
        let directSend = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+DirectSend.swift")
        #expect(directSend.contains("ContextAssemblyLogLogic.report(from:"))
        #expect(directSend.contains("preservingContextAssemblyParts("))
        // Создание assistant-сообщения со спойлером вынесено в SendBootstrap.
        let bootstrap = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+SendBootstrap.swift")
        #expect(bootstrap.contains("upsertContextAssemblyPart("))
        #expect(directSend.contains("beginAssistantMessage("))

        // `mergedDisplayParts(` — обёртка (ToolLoop), внутри которой тот же
        // `preservingContextAssemblyParts(` плюс сохранение retry-заметок.
        let toolLoop = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+ToolLoop.swift")
        #expect(toolLoop.contains("func mergedDisplayParts("))
        #expect(toolLoop.contains("into: MessageResponseMergeLogic.preservingContextAssemblyParts("))
        for path in [
            "myCoder/Sources/UILayer/Views/ChatPanelView+DirectOpenAI.swift",
            "myCoder/Sources/UILayer/Views/ChatPanelView+ToolLoop.swift",
            "myCoder/Sources/UILayer/Views/ChatPanelView+WebChat.swift"
        ] {
            let source = try RepoRoot.sourceText(path)
            let keeps = source.contains("preservingContextAssemblyParts(") || source.contains("mergedDisplayParts(existing:")
            #expect(keeps, "\(path) must keep the context spoiler")
        }

        let rowParts = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/MessageRowView+Parts.swift")
        #expect(rowParts.contains("ContextAssemblySpoilerView("))
        let enumSource = try RepoRoot.sourceText("myCoder/Sources/Core/Models/Message.swift")
        #expect(enumSource.contains("case contextAssembly(ContextAssemblyReport)"))
    }
}
