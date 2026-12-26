import Foundation
import SwiftUI

/// Isolates an inspector's lazy result and attempted-read state from a
/// retained row in another store, visit, message or stored part layout.
private struct ToolInspectorHistoryIdentity: Hashable {
    let store: ObjectIdentifier
    let bridge: ObjectIdentifier
    let visit: UUID
    let sessionID: String
    let messageID: String
    let recordIDs: [String]
}

/// Расширение `MessageRow`: рендер отдельных частей содержимого
/// сообщения (text/reasoning/tool-call/compiled-context/image). Вынесено
/// из `MessageRowView.swift`, чтобы держать файл под лимитом 600 строк.
extension MessageRow {
    /// Одна часть содержимого сообщения.
    ///
    /// Вход: `part` — часть `MessagePartContent`.
    /// Выход: соответствующее представление (пузырь markdown, спойлер
    /// reasoning, кнопка контекста, картинка; служебные шаги — EmptyView).
    /// Зависимости: `markdownBubble`, `ThinkingSpoilerView`,
    /// `compiledContextButton`, `TappableChatImage`, `MessageDisplayLogic`.
    @ViewBuilder
    /// - Input: `part` — MessagePartContent, `spoilerID` — String
    /// - Output: some View
    /// - What: Одна часть содержимого сообщения.
    /// - Dependencies: `MessagePartContent`, `View`, `MessageContentSanitizerLogic.sanitizedTextPart`, `ThinkingSpoilerView`, `MessageDisplayLogic.hasVisibleAnswer`, `EmptyView`
    package func partView(_ part: MessagePartContent, spoilerID: String) -> some View {
        switch part {
        case .text(let text):
            if let sanitized = MessageContentSanitizerLogic.sanitizedTextPart(text) {
                markdownBubble(sanitized, textPartID: spoilerID)
            }
        case .reasoning(let text):
            if !text.isEmpty {
                ThinkingSpoilerView(
                    reasoning: text,
                    duration: nil,
                    isThinking: message.isStreaming && !MessageDisplayLogic.hasVisibleAnswer(message),
                    spoilerID: spoilerID,
                    spoilers: environment?.spoilers
                )
            }
        case .stepStart, .stepFinish:
            EmptyView()
        case .toolCall:
            EmptyView()
        case .routeInfo:
            EmptyView()
        case .compiledContext(let text):
            compiledContextButton(text)
        case .orchestratorNote(let text):
            if !text.isEmpty {
                OrchestratorNoteView(text: text, spoilerID: spoilerID, spoilers: environment?.spoilers)
            }
        case .contextAssembly(let report):
            if report.hasEntries {
                ContextAssemblySpoilerView(report: report, spoilerID: spoilerID, spoilers: environment?.spoilers)
            }
        case .image(let base64, let mimeType):
            if !base64.isEmpty {
                TappableChatImage(image: ClipboardImage(base64: base64, mimeType: mimeType))
            }
        }
    }

    /// Кнопка «Контекст» для собранного пакета (часть `.compiledContext`).
    ///
    /// Вход: `text` — содержимое пакета.
    /// Выход: капсула, открывающая `CompiledContextSheet`.
    /// Зависимости: `showCompiledContext`, `AppLocalizationKey`.
    @ViewBuilder
    /// - Input: `text` — String
    /// - Output: some View
    /// - What: Кнопка «Контекст» для собранного пакета (часть `.compiledContext`).
    /// - Dependencies: `View`, `Button`, `HStack`, `Image`, `Text`, `AppLocalizationKey.locShowCompiledContext`
    package func compiledContextButton(_ text: String) -> some View {
        Button {
            // Пакет мог не читаться при первой загрузке — просим у хранилища.
            requestPartsHydration()
            showCompiledContext = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.text.magnifyingglass")
                Text(L.t(AppLocalizationKey.locShowCompiledContext))
            }
            .interfaceFont(size: 11, weight: .medium)
            .foregroundColor(Color.mimo.brand)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.mimo.brand.opacity(0.12))
            .clipShape(Capsule())
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(text.isEmpty
            ? L.t(AppLocalizationKey.locShowCompiledContext)
            : String(text.prefix(300)))
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: просит ChatPanelView догрузить тяжёлые части сообщения из БД
    ///   (слоистая загрузка чата: спойлеры и контекст открываются по запросу).
    /// - Dependencies: `MessagePartsHydrationAction`.
    @MainActor
    package func requestPartsHydration() {
        partsHydration?.run(message.id)
    }

    /// Честная кнопка «Контекст», когда пакет не собран: показывает причину
    /// (первый промпт, чат без проекта, нет соответствий, ошибка) вместо
    /// пустого окна (user complaint 2026-10-30).
    ///
    /// Вход: `summary` — текст причины.
    /// Выход: капсула с тултипом причины.
    /// Зависимости: `showCompiledContext`, `AppLocalizationKey`.
    @ViewBuilder
    /// - Input: `summary` — String
    /// - Output: some View
    /// - What: Честная кнопка «Контекст», когда пакет не собран: показывает причину (первый промпт, чат без проекта, нет соответствий, ошибка) вместо пустого окна (user complaint 2026-10-30).
    /// - Dependencies: `View`, `Button`, `HStack`, `Image`, `Text`, `AppLocalizationKey.locShowCompiledContext`
    package func contextSummaryButton(_ summary: String) -> some View {
        Button {
            showCompiledContext = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.text.magnifyingglass")
                Text(L.t(AppLocalizationKey.locShowCompiledContext))
            }
            .interfaceFont(size: 11, weight: .medium)
            .foregroundColor(Color.mimo.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.mimo.subtleFill)
            .clipShape(Capsule())
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(summary)
    }

    /// Специальная карточка для plan-тула с вопросами: `PlanQuestionCardView`
    /// вместо спойлера сырого JSON (жалоба владельца 2026-11-09).
    ///
    /// Вход: `call` — шаг вызова.
    /// Выход: карточка вопросов или спойлер.
    /// Зависимости: `PlanQuestionLogic`, `PlanQuestionCardView`.
    @ViewBuilder
    /// - Input: `call` — ToolCallInspectorStep
    /// - Output: some View
    /// - What: Специальная карточка для plan-тула с вопросами: `PlanQuestionCardView` вместо спойлера сырого JSON (жалоба владельца 2026-11-09).
    /// - Dependencies: `ToolCallInspectorStep`, `View`, `PlanQuestionLogic.isQuestionTool`, `PlanQuestionLogic.parseQuestions`, `PlanQuestionCardView`, `NotificationCenter.default`
    package func toolCallPartView(_ call: ToolCallInspectorStep) -> some View {
        if PlanQuestionLogic.isQuestionTool(call.name), call.result == nil {
            let questions = PlanQuestionLogic.parseQuestions(from: call.args)
            if !questions.isEmpty {
                PlanQuestionCardView(questions: questions) { answers in
                    NotificationCenter.default.post(
                        name: .submitPlanQuestionAnswers,
                        object: environment,
                        userInfo: ["answers": answers]
                    )
                }
            } else {
                toolCallSpoiler(call)
            }
        } else {
            toolCallSpoiler(call)
        }
    }

    /// Спойлер одного вызова инструмента.
    ///
    /// Вход: `call` — шаг вызова.
    /// Выход: `SplitToolInspectorView` с одним шагом.
    /// Зависимости: `SplitToolInspectorView`.
    /// - Input: `call` — ToolCallInspectorStep
    /// - Output: some View
    /// - What: Спойлер одного вызова инструмента.
    /// - Dependencies: `ToolCallInspectorStep`, `View`, `SplitToolInspectorView`
    package func toolCallSpoiler(_ call: ToolCallInspectorStep) -> some View {
        toolInspector(steps: [call], spoilerID: "\(message.id)#call-\(call.id)")
    }

    /// - Input: steps in one spoiler and its stable disclosure ID.
    /// - Output: an inspector whose lazy results belong to the row's exact history scope.
    /// - What: scopes both grouped and single-call inspectors without altering inline tool output.
    /// - Dependencies: `MessagePartsHydrationAction`, `SplitToolInspectorView`.
    package func toolInspector(steps: [ToolCallInspectorStep], spoilerID: String) -> some View {
        let owner = partsHydration
        let records = message.litePartRecordIDs
        let identity = owner.flatMap { bound in
            records.map {
                ToolInspectorHistoryIdentity(store: bound.store, bridge: bound.bridge, visit: bound.visitID,
                                             sessionID: bound.sessionID, messageID: message.id, recordIDs: $0)
            }
        }
        let snapshot = owner == nil ? nil : message.liteToolResultSnapshotID
        let parts = snapshot == nil ? [:] : ToolResultReadLogic.eligibleParts(in: message)
        let refreshed = ToolResultReadLogic.refreshingOwnedAvailability(
            in: steps, eligible: parts, snapshotID: snapshot)
        return SplitToolInspectorView(
            steps: refreshed, messageID: message.id, isMessageLive: !message.isFinished,
            messageActionSessionID: sessionID,
            spoilerID: spoilerID, spoilers: environment?.spoilers, eligibleResultParts: parts,
            snapshotID: snapshot,
            resultReader: { receipt in owner?.readToolResult(message.id, receipt) })
            .id(identity)
    }

    /// Является ли шаг «plan-вопросом» без ответа.
    ///
    /// Вход: `call` — шаг вызова.
    /// Выход: true — показать карточку вопросов.
    /// Зависимости: `PlanQuestionLogic`.
    /// - Input: `call` — ToolCallInspectorStep
    /// - Output: Bool
    /// - What: Является ли шаг «plan-вопросом» без ответа.
    /// - Dependencies: `ToolCallInspectorStep`, `PlanQuestionLogic.isQuestionTool`
    package func isPendingQuestion(_ call: ToolCallInspectorStep) -> Bool {
        PlanQuestionLogic.isQuestionTool(call.name) && call.result == nil
    }

    /// - Input: `approval` — ожидающее одобрение.
    /// - Output: карточка одобрения инструмента.
    /// - What: собирает WebToolApprovalCardView с уведомлением и флагом destructive.
    /// - Dependencies: `WebToolApprovalCardView`, `PendingToolApproval`.
    func approvalCard(_ approval: PendingToolApproval) -> some View {
        WebToolApprovalCardView(
            approvalID: approval.id,
            tool: approval.tool,
            message: approval.message,
            notificationName: .localToolApprovalResolved,
            isDestructive: approval.isDestructive
        )
    }
}
