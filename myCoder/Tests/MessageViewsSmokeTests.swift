import AppKit
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие компонент чата: строки сообщений, markdown, карточки
/// действий, спойлеры, откат и картинки. Вью настоящие, данные — реальные
/// модельные структуры; колбэки — пустые замыкания (это тестовые двойники
/// пользовательских действий, не заглушки production-логики).
@MainActor
@Suite("View smoke: сообщения и markdown")
struct MessageViewsSmokeTests {

    // MARK: - Фикстуры

    private func richMessage() -> Message {
        var message = Message(
            id: "m1",
            role: .assistant,
            content: """
            # Заголовок

            Обычный **жирный** текст и `inline code`.

            - пункт один
            - пункт два

            1. первый
            2. второй

            > цитата

            ```swift
            let x = 1
            ```

            ![схема](scheme.png)
            """,
            toolCalls: [
                ToolCall(name: "read_file", arguments: "{\"path\":\"A.swift\"}", result: "ok"),
            ],
            isStreaming: false,
            files: [FileInfo(name: "A.swift", type: .swift, path: "/p/A.swift")],
            tokensAdded: 10,
            tokensRemoved: 2,
            parts: [
                .text("hello"),
                .reasoning("думаю"),
                .toolCall(name: "read_file", args: "{}", result: "ok", callID: "c1"),
                .stepStart,
                .stepFinish,
                .routeInfo(chips: ["internal", "model-x"]),
                .compiledContext("контекст"),
            ],
            reasoning: "думаю",
            reasoningSegments: ["думаю", "ещё"],
            isFinished: true,
            reasoningStartedAt: Date().addingTimeInterval(-3),
            reasoningEndedAt: Date(),
            usage: UsageCapture(promptTokens: 100, completionTokens: 20, costUSD: nil, modelID: "model-x", providerID: "internal"),
            sendInfo: MessageSendInfo(modelID: "model-x", providerID: "internal",
                                      temperature: 0.2, topP: 0.9, maxTokens: 4096,
                                      systemPrompt: "sys", variant: "high",
                                      tools: ["read_file"]),
            rawResponses: ["data: {\"choices\":[]}"],
            contextSummary: "собрано 3 источника"
        )
        message.pendingApprovalID = "a1"
        message.pendingApprovalTool = "run_command"
        message.pendingApprovalMessage = "rm -rf build"
        message.pendingApprovalIsDestructive = true
        return message
    }

    private func userMessage() -> Message {
        Message(id: "m2", role: .user, content: "Привет", isFinished: true,
                attachedImages: [ClipboardImage(base64: "", mimeType: "image/png")])
    }

    // MARK: - MessageRow

    @Test("MessageRow: ассистент с тулами/рассуждениями/маршрутом")
    func messageRowAssistant() {
        let state = ViewSmokeHarness.makeState("msg-row-a")
        ViewSmokeHarness.render(
            MessageRow(message: richMessage(), projectRoot: "/tmp/project",
                       sessionID: "s1", pairIndex: 0, isHighlighted: true),
            state: state, sizes: [CGSize(width: 900, height: 700)])
    }

    @Test("MessageRow: пользователь с картинкой, подсветкой и стримингом")
    func messageRowUser() {
        let state = ViewSmokeHarness.makeState("msg-row-u")
        ViewSmokeHarness.render(
            MessageRow(message: userMessage(), projectRoot: "",
                       sessionID: nil, pairIndex: nil, isHighlighted: false),
            state: state, sizes: [CGSize(width: 700, height: 500)])
    }

    @Test("MessageRow: стриминговый ассистент без данных")
    func messageRowStreaming() {
        let state = ViewSmokeHarness.makeState("msg-row-s")
        let message = Message(id: "m3", role: .assistant, content: "",
                              isStreaming: true, isFinished: false)
        ViewSmokeHarness.render(
            MessageRow(message: message, projectRoot: "",
                       sessionID: nil, pairIndex: nil, isHighlighted: false),
            state: state, sizes: [CGSize(width: 700, height: 400)])
    }

    // MARK: - Части строки

    @Test("RouteChipsView, ThinkingSpoiler, ColumnResizeHandle")
    func messageRowParts() {
        let state = ViewSmokeHarness.makeState("msg-parts")
        ViewSmokeHarness.render(RouteChipsView(chips: ["internal", "local", "model-x"]),
                                state: state, sizes: [CGSize(width: 600, height: 60)])
        ViewSmokeHarness.render(
            ThinkingSpoilerView(reasoning: "долгие рассуждения", duration: 12,
                                isThinking: false),
            state: state, sizes: [CGSize(width: 600, height: 200)])
        ViewSmokeHarness.render(
            ThinkingSpoilerView(reasoning: "", duration: nil, isThinking: true),
            state: state, sizes: [CGSize(width: 600, height: 120)])
        ViewSmokeHarness.render(
            ColumnResizeHandle(width: .constant(320), minWidth: 240, maxWidth: 480),
            state: state, sizes: [CGSize(width: 20, height: 300)])
    }

    @Test("SplitToolInspectorView: раскрытый и свёрнутый")
    func splitInspector() {
        let state = ViewSmokeHarness.makeState("msg-inspector")
        let steps = [
            ToolCallInspectorStep(id: "s1", name: "read_file", args: "{\"path\":\"A\"}",
                                  result: "ok", callID: "c1", hasStoredResult: true),
            ToolCallInspectorStep(id: "s2", name: "run_command", args: "{}",
                                  result: nil, callID: nil, hasStoredResult: false),
        ]
        ViewSmokeHarness.render(
            SplitToolInspectorView(steps: steps, messageID: "m1",
                                   isMessageLive: false,
                                   initiallyExpanded: true),
            state: state, sizes: [CGSize(width: 900, height: 600)])
        ViewSmokeHarness.render(
            SplitToolInspectorView(steps: steps, messageID: "m1",
                                   isMessageLive: true,
                                   initiallyExpanded: false),
            state: state, sizes: [CGSize(width: 600, height: 300)])
    }

    @Test("Карточки действий и изменений файлов")
    func actionCards() {
        let state = ViewSmokeHarness.makeState("msg-cards")
        ViewSmokeHarness.render(MessageActionButton(icon: "doc.on.doc", tooltip: "Копировать",
                                                    isActive: false, action: {}),
                                state: state, sizes: [CGSize(width: 200, height: 40)])
        ViewSmokeHarness.render(FileChangeSummaryRow(path: "Sources/A.swift",
                                                     additions: 10, deletions: 2),
                                state: state, sizes: [CGSize(width: 500, height: 60)])
        ViewSmokeHarness.render(
            MessageSendInfoFooter(info: MessageSendInfo(modelID: "m", providerID: "p",
                                                        temperature: 0.2, tools: ["read_file"])),
            state: state, sizes: [CGSize(width: 600, height: 60)])
        ViewSmokeHarness.render(
            MessageSendInfoCard(info: MessageSendInfo(modelID: "m", providerID: "p",
                                                      systemPrompt: "sys")),
            state: state, sizes: [CGSize(width: 600, height: 300)])
        ViewSmokeHarness.render(CompiledContextSheet(text: "полный контекст", fallback: nil),
                                state: state, sizes: [CGSize(width: 700, height: 500)])
        ViewSmokeHarness.render(CompiledContextSheet(text: "", fallback: "нет данных"),
                                state: state, sizes: [CGSize(width: 700, height: 500)])
    }

    @Test("WebToolApprovalCardView: destructive и обычная")
    func approvalCards() {
        let state = ViewSmokeHarness.makeState("msg-approval")
        ViewSmokeHarness.render(
            WebToolApprovalCardView(approvalID: "a1", tool: "run_command",
                                    message: "rm -rf build",
                                    notificationName: Notification.Name("test.approval"),
                                    isDestructive: true),
            state: state, sizes: [CGSize(width: 600, height: 260)])
        ViewSmokeHarness.render(
            WebToolApprovalCardView(approvalID: "a2", tool: "write_file",
                                    message: "запись файла",
                                    notificationName: Notification.Name("test.approval"),
                                    isDestructive: false),
            state: state, sizes: [CGSize(width: 600, height: 260)])
    }

    // MARK: - Markdown

    @Test("MessageRowMarkdownView: проза/код/картинка, обе темы")
    func markdownSegments() {
        let state = ViewSmokeHarness.makeState("msg-markdown")
        let segments: [MarkdownMediaSegment] = [
            .prose("# Заголовок\n\nТекст **жирный** и `код`"),
            .code(language: "swift", code: "let x = 1\nprint(x)"),
            .image(alt: "схема", source: "missing.png"),
        ]
        ViewSmokeHarness.render(
            MessageRowMarkdownView(segments: segments, isUser: false,
                                   projectRoot: nil, isLightInterface: nil),
            state: state, sizes: [CGSize(width: 700, height: 600)])
        ViewSmokeHarness.render(
            MessageRowMarkdownView(segments: segments, isUser: true,
                                   projectRoot: "/tmp/p", isLightInterface: true),
            state: state, sizes: [CGSize(width: 700, height: 600)])
    }

    @Test("MarkdownText: все виды блоков")
    func markdownBlocks() {
        let state = ViewSmokeHarness.makeState("msg-markdown-blocks")
        let text = """
        # H1
        ## H2
        ### H3

        Обычный текст с **жирным**, *курсивом*, `кодом` и [ссылкой](https://example.com).

        - пункт
        - пункт 2

        1. первый
        2. второй

        > цитата

        ---

        ```python
        print("hi")
        ```
        """
        ViewSmokeHarness.render(MarkdownText(text: text, fontSize: 14),
                                state: state, sizes: [CGSize(width: 700, height: 800)])
        ViewSmokeHarness.render(MarkdownInline(text: "**a** `b` [c](https://e.com)", fontSize: 14),
                                state: state, sizes: [CGSize(width: 400, height: 60)])
        ViewSmokeHarness.render(MarkdownInline(text: "просто текст", fontSize: 12),
                                state: state, sizes: [CGSize(width: 300, height: 40)])
    }

    @Test("CodeBlockSpoilerView: раскрыт и свёрнут")
    func codeSpoiler() {
        let state = ViewSmokeHarness.makeState("msg-code")
        ViewSmokeHarness.render(CodeBlockSpoilerView(language: "swift",
                                                     code: "let x = 1\nlet y = 2",
                                                     startsExpanded: true),
                                state: state, sizes: [CGSize(width: 600, height: 300)])
        ViewSmokeHarness.render(CodeBlockSpoilerView(language: "", code: "",
                                                     startsExpanded: false),
                                state: state, sizes: [CGSize(width: 600, height: 120)])
    }

    @Test("ContextUsageBadge и Indicator: разные заполнения")
    func contextUsageViews() {
        let state = ViewSmokeHarness.makeState("msg-usage")
        ViewSmokeHarness.render(
            ContextUsageBadge(usage: ContextUsage(usedTokens: 100, limitTokens: 1000)),
            state: state, sizes: [CGSize(width: 200, height: 40)])
        ViewSmokeHarness.render(
            ContextUsageBadge(usage: ContextUsage(usedTokens: 950, limitTokens: 1000)),
            state: state, sizes: [CGSize(width: 200, height: 40)])
        ViewSmokeHarness.render(
            ContextUsageIndicator(usage: ContextUsage(usedTokens: 500, limitTokens: 0)),
            state: state, sizes: [CGSize(width: 300, height: 200)])
    }

    @Test("RawResponseSpoilerView: с событиями и пустой")
    func rawResponse() {
        let state = ViewSmokeHarness.makeState("msg-raw")
        ViewSmokeHarness.render(RawResponseSpoilerView(rawEvents: ["data: {}", "data: [DONE]"]),
                                state: state, sizes: [CGSize(width: 600, height: 300)])
        ViewSmokeHarness.render(RawResponseSpoilerView(rawEvents: []),
                                state: state, sizes: [CGSize(width: 600, height: 100)])
    }

    // MARK: - Откат

    private func rollbackReport() -> RollbackReport {
        let plan = RollbackPlan(
            targetMessageID: "m1",
            full: true,
            steps: [
                RollbackStep(entryID: "e1", snapshotID: "s1", path: "A.swift",
                             actionType: "write_file", status: .done, reason: nil),
                RollbackStep(entryID: nil, snapshotID: nil, path: "B.swift",
                             actionType: "run_command", status: .blocked,
                             reason: "необратимо"),
            ],
            visibilityCutMessageID: "m1",
            stopReason: "необратимый шаг",
            promptRestore: "восстановить запрос"
        )
        return RollbackReport(
            plan: plan,
            stages: [RollbackStage(title: "Восстановление", success: true, detail: "ok")],
            diffs: [RollbackFileDiff(path: "A.swift", before: "old", after: "new")],
            error: nil
        )
    }

    @Test("RollbackChipView и RollbackChipMessageView")
    func rollbackChip() {
        let state = ViewSmokeHarness.makeState("msg-rollback")
        let data = RollbackChipData(createdAt: Date(), full: true, summary: "откат выполнен",
                                    report: rollbackReport())
        ViewSmokeHarness.render(RollbackChipView(data: data),
                                state: state, sizes: [CGSize(width: 600, height: 120)])
        if let encoded = RollbackChipCodec.encode(data) {
            ViewSmokeHarness.render(RollbackChipMessageView(content: encoded),
                                    state: state, sizes: [CGSize(width: 600, height: 120)])
        }
        ViewSmokeHarness.render(RollbackChipMessageView(content: "обычный текст"),
                                state: state, sizes: [CGSize(width: 600, height: 60)])
    }

    @Test("RollbackReportSheet и строки диффа")
    func rollbackSheet() {
        let state = ViewSmokeHarness.makeState("msg-rollback-sheet")
        let report = rollbackReport()
        ViewSmokeHarness.render(RollbackReportSheet(report: report),
                                state: state, sizes: [CGSize(width: 800, height: 600)])
        ViewSmokeHarness.render(RollbackDiffRow(diff: RollbackFileDiff(path: "A.swift",
                                                                       before: "a", after: "b")),
                                state: state, sizes: [CGSize(width: 600, height: 120)])
    }

    // MARK: - Картинки

    @Test("Коллажи и превью картинок: пустые, одиночные, набор")
    func imageViews() {
        let state = ViewSmokeHarness.makeState("msg-images")
        let empty = ClipboardImage(base64: "", mimeType: "image/png")
        ViewSmokeHarness.render(MessageImageCollageView(images: []),
                                state: state, sizes: [CGSize(width: 400, height: 100)])
        ViewSmokeHarness.render(MessageImageCollageView(images: [empty]),
                                state: state, sizes: [CGSize(width: 400, height: 300)])
        ViewSmokeHarness.render(
            MessageImageCollageView(images: [empty, empty, empty, empty, empty]),
            state: state, sizes: [CGSize(width: 500, height: 400)])
        ViewSmokeHarness.render(ChatImagePathCollageView(paths: ["/tmp/missing.png"]),
                                state: state, sizes: [CGSize(width: 400, height: 300)])
        ViewSmokeHarness.render(InlineImagePreviewSheet(path: "/tmp/missing.png"),
                                state: state, sizes: [CGSize(width: 600, height: 400)])
        ViewSmokeHarness.render(
            TappableChatImage(image: empty, maxWidth: 200, maxHeight: 200,
                              fillThumbnail: false, thumbnailSize: 100,
                              fixedSize: nil),
            state: state, sizes: [CGSize(width: 220, height: 220)])
        ViewSmokeHarness.render(SentImagePreviewSheet(image: empty),
                                state: state, sizes: [CGSize(width: 600, height: 400)])
        ViewSmokeHarness.render(ComposerAttachmentPreview(store: MessageAttachmentStore()),
                                state: state, sizes: [CGSize(width: 300, height: 80)])
        ViewSmokeHarness.render(
            MarkdownImageMessageView(source: "missing.png", alt: "схема",
                                     projectRoot: nil, maxWidth: 300, maxHeight: 200),
            state: state, sizes: [CGSize(width: 400, height: 300)])
        ViewSmokeHarness.render(MarkdownImagePreviewSheet(path: "/tmp/missing.png", title: "схема"),
                                state: state, sizes: [CGSize(width: 600, height: 400)])
        ViewSmokeHarness.render(AttachmentImportErrorBanner(store: MessageAttachmentStore()),
                                state: state, sizes: [CGSize(width: 400, height: 80)])
    }
}
