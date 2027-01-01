import SwiftUI

package struct MessageRow: View {
    package let message: Message
    package var projectRoot: String = ""
    /// Сессия чата и номер пары (вопрос + ответ) — ключ кэша
    /// отрендеренных сообщений. `nil` отключает кэширование (строка вне
    /// чата), но рендер остаётся рабочим.
    package var sessionID: String? = nil
    package var pairIndex: Int? = nil
    /// Outlined while a notification tap is walking the user to this row.
    package var isHighlighted: Bool = false
    /// Тема оформления на момент создания строки. Входит в equatable-
    /// отпечаток: без неё смена темы не перерисовывала закэшированные
    /// `.equatable()` строки — текст оставался серым до переоткрытия чата
    /// (owner 2026-12-08). Дефолт захватывает активную палитру при создании.
    package var theme: AppTheme
    /// Explicit scope for standalone rendering; nil retains the ordinary process palette.
    package var appearance: PassiveRenderAppearance? = nil
    package var partsHydration: MessagePartsHydrationAction? = nil
    /// Rows live in a LazyVStack keyed by message id, so their stored inputs
    /// do not change on a theme switch. Reading `colorScheme` directly makes
    /// every visible row re-evaluate its palette (and its cards) instead of
    /// keeping the old black surface or white text.
    @Environment(\.colorScheme) private var colorScheme
    /// Кэши отрисовки окна (книга, п. 3.4); без них (строка вне окна
    /// приложения) строка разбирается без кэша.
    @Environment(AppEnvironment.self) var environment: AppEnvironment?
    @Environment(WorkspaceRenderedRowsPresentation.self) private var workspaceRenderedRows: WorkspaceRenderedRowsPresentation?
    @Environment(\.chatExportWindowID) var messageActionWindowID
    @State var copied = false
    @State var showRawText = false
    /// Internal: используется расширением частей в отдельном файле
    /// (`MessageRowView+Parts.swift`).
    @State package var showCompiledContext = false

    /// - Input: row data and optional explicit caller-owned appearance/theme.
    /// - Output: the same row and its immutable render identity.
    /// - What: an appearance owner determines its row theme before any live process palette lookup; ordinary nil retains the original default.
    /// - Dependencies: PassiveRenderAppearance, Color.mimo.
    package init(message: Message, projectRoot: String = "", sessionID: String? = nil,
                 pairIndex: Int? = nil, isHighlighted: Bool = false, theme: AppTheme? = nil,
                 appearance: PassiveRenderAppearance? = nil, partsHydration: MessagePartsHydrationAction? = nil) {
        self.message = message
        self.projectRoot = projectRoot
        self.sessionID = sessionID
        self.pairIndex = pairIndex
        self.isHighlighted = isHighlighted
        self.theme = appearance?.theme ?? theme ?? Color.mimo.appThemeNow
        self.appearance = appearance
        self.partsHydration = partsHydration
    }

    /// The sheet content is derived from the message itself — the persisted
    /// `.compiledContext` part and `contextSummary`. Transient `@State` could
    /// be empty exactly when the sheet is presented (row recreated, session
    /// reloaded), which is how the user got an empty "Контекст" window.
    private var contextSheetContent: MessageContextSheetLogic.Content {
        MessageContextSheetLogic.content(for: message)
    }

    private var displayTexts: [String] {
        // S1d: у строки в чате тексты берутся из кэшированных данных рендера
        // (билдер чистит один раз на промах кэша). Прямая чистка на каждый
        // доступ к этому computed-свойству (messageText, экшены, вердикты)
        // гоняла все regex-проходы по полному тексту на каждый body-pass —
        // это и был главный расход главного потока при открытии чата.
        if let key = renderedKey {
            return MainActor.assumeIsolated {
                cachedRow(key).displayTexts
            }
        }
        let partTexts = message.parts.compactMap { part -> String? in
            if case .text(let text) = part { return text }
            return nil
        }
        return MessageContentSanitizerLogic.displayTexts(
            partTexts: partTexts,
            fallback: message.content
        )
    }

    var messageText: String {
        displayTexts.joined(separator: "\n\n")
    }

    private var hasBrowserScreenshots: Bool {
        message.parts.contains { part in
            if case .toolCall("browser_fetch", _, _, _) = part { return true }
            return false
        }
    }

    private var reasoningText: String {
        let base = MessageResponseMergeLogic.reasoningForDisplay(message)
        if !base.isEmpty { return base }
        // Models that inline <think> blocks (Qwen/DeepSeek-style free
        // routers) carry no separate reasoning channel — surface the
        // extracted thinking in the spoiler instead of leaking tags.
        return ThinkTagLogic.inlineThinking(in: rawJoinedText)
    }

    /// Unsanitized answer text for think extraction (display text already
    /// has the blocks stripped, so it can never be the source).
    private var rawJoinedText: String {
        let partTexts = message.parts.compactMap { part -> String? in
            if case .text(let text) = part { return text }
            return nil
        }
        return (partTexts.isEmpty ? [message.content] : partTexts).joined(separator: "\n\n")
    }

    private var reasoningBlocks: [String] {
        let fromParts = message.parts.compactMap { part -> String? in
            if case .reasoning(let text) = part, !text.isEmpty { return text }
            return nil
        }
        if !fromParts.isEmpty { return fromParts }
        let legacy = reasoningText
        return legacy.isEmpty ? [] : [legacy]
    }

    private var showsThinkingSpoiler: Bool {
        message.role == .assistant
            && (!reasoningBlocks.isEmpty || (message.isStreaming && !MessageDisplayLogic.hasVisibleAnswer(message)))
    }

    private var isThinkingInProgress: Bool {
        message.isStreaming && !MessageDisplayLogic.hasVisibleAnswer(message)
    }

    private var showsActionBar: Bool {
        MessageEditLogic.shouldShowActions(
            hasToolCalls: hasToolCalls,
            isStreaming: message.isStreaming,
            canEdit: MessageEditLogic.canEdit(message),
            displayText: messageText,
            hasAttachments: !(message.files ?? []).isEmpty
                || !MessageDisplayLogic.attachedImagesForDisplay(message).isEmpty
                || MessageDisplayLogic.hasImageParts(message),
            isInterruptedAssistant: message.role == .assistant && message.wasInterrupted
        )
    }

    private var hasToolCalls: Bool {
        message.parts.contains {
            if case .toolCall = $0 { return true }
            return false
        }
    }

    private var isTrailing: Bool {
        MessageRowLayoutLogic.isTrailing(role: message.role)
    }

    /// Resolved image paths found in the message's text (plan item 13.1).
    /// Uses the display text, so protocol blocks are already stripped.
    /// Берутся из кэша отрендеренных строк, когда он доступен (иначе —
    /// прямой разбор).
    @MainActor
    private var inlineImagePaths: [String] {
        guard let key = renderedKey else {
            return ChatImagePathLogic.extractImagePaths(
                from: messageText,
                projectRoot: projectRoot.isEmpty ? nil : projectRoot,
                cache: environment?.imagePaths
            )
        }
        return cachedRow(key).inlineImagePaths
    }

    package var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if isTrailing {
                // Telegram-style: user bubble hugs the trailing edge.
                Spacer(minLength: 40)

                VStack(alignment: .trailing, spacing: MessageRowLayoutLogic.actionBarSpacing) {
                    messageContent

                    if showsActionBar {
                        messageActions
                    }
                }
                .frame(maxWidth: MessageRowLayoutLogic.userBubbleMaxWidth, alignment: .trailing)

                Image(systemName: "person.circle").interfaceFont(size: 14).foregroundColor(Color.mimo.cyan).frame(width: 20)
            } else {
                if message.role == .assistant {
                    Image(systemName: "sparkle").interfaceFont(size: 14).foregroundColor(appearance?.color(\.brand) ?? Color.mimo.brand).frame(width: 20)
                }

                VStack(alignment: .leading, spacing: 8) {
                    if let routeChips = webRouteChips, !routeChips.isEmpty {
                        RouteChipsView(chips: routeChips)
                    }
                    if showsThinkingSpoiler, reasoningBlocks.isEmpty {
                        ThinkingSpoilerView(
                            reasoning: reasoningText,
                            duration: message.reasoningDuration,
                            isThinking: isThinkingInProgress,
                            spoilerID: "\(message.id)#thinking",
                            onExpand: { requestPartsHydration() },
                            spoilers: environment?.spoilers
                        )
                    }
                    messageContent
                    ForEach(Array(message.toolProgress.cards.enumerated()), id: \.offset) { _, card in
                        StreamingToolCardView(card: card)
                    }

                    if showsActionBar {
                        HStack(spacing: 0) {
                            messageActions
                            Spacer(minLength: 0)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer().frame(width: 20)
            }
        }
        .padding(.horizontal, 16)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill((appearance?.color(\.brand) ?? Color.mimo.brand).opacity(isHighlighted ? 0.10 : 0))
                .padding(.horizontal, 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke((appearance?.color(\.brand) ?? Color.mimo.brand).opacity(isHighlighted ? 0.55 : 0), lineWidth: 1.5)
                .padding(.horizontal, 8)
        )
        .animation(.easeInOut(duration: 0.25), value: isHighlighted)
        .sheet(isPresented: $showCompiledContext) {
            CompiledContextSheet(
                text: contextSheetContent.text,
                fallback: contextSheetContent.fallback
            )
        }
    }

    @ViewBuilder
    private var messageContent: some View {
        // Raw mode replaces the rendered body with the captured wire events.
        if showRawText {
            VStack(alignment: .leading, spacing: 8) {
                rawTextBubble
                ForEach(message.pendingApprovals) { approval in
                    approvalCard(approval)
                }
            }
        } else {
            formattedContent
        }

    }

    @ViewBuilder
    private var formattedContent: some View {
        // Вердикт проверки цели — чип со спойлером, а не сырой JSON
        // (жалоба владельца 2026-11-09).
        if message.role == .assistant,
           let verdict = GoalVerdictPresentationLogic.presentation(in: messageText) {
            GoalVerdictCard(presentation: verdict)
        // Системное сообщение с чипом отката рендерится как оранжевый чип,
        // а не как сырой текст маркера.
        } else if message.role == .system, message.content.hasPrefix(RollbackChipCodec.marker) {
            RollbackChipMessageView(content: message.content)
        } else {
            formattedMessageBody
        }

        if let approvalID = message.pendingApprovalID,
           let tool = message.pendingApprovalTool {
            WebToolApprovalCardView(
                approvalID: approvalID,
                tool: tool,
                message: message.pendingApprovalMessage ?? "",
                isDestructive: message.pendingApprovalIsDestructive
            )
        }

        // Пункт 13.1: пути-картинки из текста — превью под контентом.
        if !inlineImagePaths.isEmpty {
            ChatImagePathCollageView(paths: inlineImagePaths)
                .padding(.top, 2)
        }

        // Результаты хода: созданные/изменённые файлы в один клик (книга, п. 7.4).
        if message.role == .assistant, !message.parts.isEmpty {
            TurnArtifactsBlock(parts: message.parts, projectRoot: projectRoot)
        }

        if let added = message.tokensAdded, let removed = message.tokensRemoved, added + removed > 0 {
            FileChangeSummaryRow(path: message.agentName ?? "Changes", additions: added, deletions: removed)
        }

        // All saved parts and the request receipt share one entry point.
        switch MessageContextDestination(message) {
        case .request(let captured):
            PointRequestButton(snapshot: captured, message: message, sessionID: sessionID,
                               partsHydration: partsHydration, openSaved: openSavedContext)
        case .saved:
            SavedContextButton(open: openSavedContext)
        case .absent:
            EmptyView()
        }

        if let info = message.sendInfo {
            MessageSendInfoFooter(info: info)
        }
    }

    /// - Input: the current formatted message row.
    /// - Output: the same text and optionally the visible image collage.
    /// - What: computes the display projection once, not once to test
    ///   emptiness and a second time to construct the collage.
    /// - Dependencies: MessageDisplayLogic.imagesForCollage, contentSegments.
    @ViewBuilder
    private var formattedMessageBody: some View {
        let projection = MessageDisplayLogic.imagesForCollage(message)
        if projection.totalImageCount == 0 {
            ForEach(Array(contentSegments.enumerated()), id: \.offset) { index, segment in
                segmentView(segment, index: index)
            }
        } else {
            contentWithImages(projection)
        }
    }

    /// Контент сообщения вместе с коллажем картинок (C5).
    ///
    /// У пользовательского сообщения коллаж стоит СЛЕВА от текста — так
    /// вложение не отрывается от вопроса. У остальных ролей коллаж идёт под
    /// контентом. `.image`-части исключены из вертикального потока, иначе они
    /// дублировались бы под текстом.
    ///
    /// Вход: `contentSegments`, готовая проекция картинок, `isTrailing`.
    /// Выход: HStack/VStack с коллажем и сегментами сообщения.
    /// Что: выбирает расположение коллажа по роли, сохраняя порядок сегментов.
    /// Зависимости: `MessageImageCollageView`, `segmentView`.
    @ViewBuilder
    private func contentWithImages(_ projection: MessageImageCollageProjection) -> some View {
        if isTrailing {
            let segments = contentSegments
            HStack(alignment: .top, spacing: 8) {
                MessageImageCollageView(projection: projection, browserScreenshots: hasBrowserScreenshots)
                VStack(alignment: .trailing, spacing: 8) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                        segmentView(segment, index: index)
                    }
                }
            }
        } else if let timeline = MessageDisplayLogic.browserScreenshotTimeline(message) {
            ForEach(Array(timeline.enumerated()), id: \.offset) { index, segment in
                Group {
                    if case .part(.image(let data, let type)) = segment {
                        MessageImageCollageView(images: [ClipboardImage(base64: data, mimeType: type)], browserScreenshots: true)
                    } else {
                        segmentView(segment, index: index)
                    }
                }
                .modifier(BrowserScreenshotSegmentLayout(index: index, segment: segment))
            }
        } else {
            let segments = contentSegments
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    segmentView(segment, index: index)
                }
            }
            MessageImageCollageView(projection: projection, browserScreenshots: hasBrowserScreenshots)
        }
    }

    /// Один сегмент содержимого сообщения.
    ///
    /// Вход: `segment` — часть текста, reasoning, tool-call или approval.
    /// Выход: соответствующее представление.
    /// Зависимости: `partView`, `ThinkingSpoilerView`,
    /// `SplitToolInspectorView`, `approvalCard`.
    /// Стабильный ключ спойлера сегмента: сообщение + позиция сегмента.
    /// Позиции при стриме только дописываются в конец, поэтому ключ не
    /// меняется на чанках — состояние раскрытия переживает пересоздание
    /// вью, но не переживает вход в чат/перезапуск (ChatSpoilerStore).
    ///
    /// - Input: `index` — позиция сегмента в сообщении.
    /// - Output: ключ вида `messageID#segN`.
    /// - What: ключ не зависит от текста, поэтому не меняется на чанках.
    /// - Dependencies: нет.
    private func spoilerID(forSegmentIndex index: Int) -> String {
        "\(message.id)#seg\(index)"
    }

    @ViewBuilder
    /// - Input: сегмент и индекс.
    /// - Output: вью сегмента.
    /// - What: для части рисует partView, для reasoning — ThinkingSpoilerView.
    /// - Dependencies: `MessageContentSegment`, `partView`, `spoilerID`, `ThinkingSpoilerView`.
    private func segmentView(_ segment: MessageContentSegment, index: Int) -> some View {
        switch segment {
        case .part(let part):
            partView(part, spoilerID: spoilerID(forSegmentIndex: index))
        case .reasoning(let segmentID, let blocks):
            ThinkingSpoilerView(
                reasoning: blocks.joined(separator: "\n\n"),
                duration: message.reasoningDuration,
                isThinking: isThinkingInProgress,
                spoilerID: "\(message.id)#\(segmentID)",
                spoilers: environment?.spoilers
            )
        case .toolCalls(let calls):
            if calls.contains(where: isPendingQuestion) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(calls) { call in
                        toolCallPartView(call)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // First call, not shifting segment index, owns the disclosure.
                toolInspector(steps: calls, spoilerID: "\(message.id)#tools-\(calls.first?.id ?? "empty")")
            }
        case .approval(let approval):
            approvalCard(approval)
        }
    }

    @MainActor
    private var contentSegments: [MessageContentSegment] {
        guard let key = renderedKey else { return computedContentSegments }
        return cachedRow(key).contentSegments
    }

    /// Fallback без кэша (строка вне чата): прямой разбор, как раньше.
    private var computedContentSegments: [MessageContentSegment] {
        MessageContentSegment.build(
            from: MessageRowPartsLogic.displayParts(
                parts: MessageDisplayLogic.withoutImageParts(
                    MessageDisplayLogic.chatDisplayParts(message.parts)
                ),
                content: message.content
            ),
            approvals: message.pendingApprovals,
            toolResultMeta: message.toolResultMeta
        )
    }

    /// - Input: ключ пары.
    /// - Output: данные рендера строки из кэша окна (на промах — собранные).
    /// - What: одна точка доступа к кэшу строк для текста, картинок и сегментов.
    /// - Dependencies: `WorkspaceRenderedRowsPresentation`, `AppEnvironment.renderedRows`, `RenderedPairBuilder`.
    @MainActor
    private func cachedRow(_ key: RenderedMessageKey) -> RenderedRowData {
        if let workspaceRenderedRows {
            return workspaceRenderedRows.row(for: message, at: key, projectRoot: projectRoot,
                                             imagePaths: environment?.imagePaths)
        }
        guard let environment else {
            return RenderedPairBuilder.buildRow(message: message, projectRoot: projectRoot)
        }
        return environment.renderedRows.row(for: message, at: key, projectRoot: projectRoot,
                                            imagePaths: environment.imagePaths)
    }

    /// Ключ кэша пары, когда известны сессия и номер пары.
    ///
    /// Стриминг не кэшируется (`RenderedMessageCacheLogic.shouldCache`):
    /// запись фиксируется только когда ответ завершён, иначе промежуточный
    /// текст закреплялся бы в памяти.
    private var renderedKey: RenderedMessageKey? {
        guard RenderedMessageCacheLogic.shouldCache(isStreaming: message.isStreaming),
              let sessionID, let pairIndex else { return nil }
        return RenderedMessageKey(sessionID: sessionID, pairIndex: pairIndex)
    }

    /// Route metadata chips (provider/model/effort/remote chat) from a web
    /// provider turn. Rendered in the header, never in the answer text
    /// (user directive 2026-09-08).
    private var webRouteChips: [String]? {
        message.parts.compactMap { part -> [String]? in
            if case .routeInfo(let chips) = part { return chips }
            return nil
        }.first
    }

    /// Markdown-пузырь текстовой части сообщения (вынесен в отдельный
    /// компонент `MessageRowMarkdownView` — см. его документацию).
    ///
    /// Вход: `text` — очищенная проза, `textPartID` — ID части сообщения.
    /// Выход: пузырь с прозой, кодом и инлайн-картинками.
    /// Зависимости: `MessageRowMarkdownView`, `RenderedMessageStore`.
    @MainActor
    /// - What: берёт готовые сегменты из кэша отрендеренных строк (или парсит) и рисует пузырь.
    package func markdownBubble(_ text: String, textPartID: String) -> some View {
        // Сегменты из кэша отрендеренных строк (без повторного парсинга);
        // при отсутствии кэша — прямой разбор.
        let segments: [MarkdownMediaSegment]
        if let key = renderedKey {
            segments = cachedRow(key).segmentsByText[text] ?? MessageRowMarkdownLogic.segments(from: text)
        } else {
            segments = MessageRowMarkdownLogic.segments(from: text)
        }
        return MessageRowMarkdownView(
            segments: segments,
            isUser: message.role == .user,
            projectRoot: projectRoot.isEmpty ? nil : projectRoot,
            isLightInterface: appearance?.theme.isLight ?? (colorScheme == .light),
            textPartID: textPartID,
            spoilers: environment?.spoilers,
            appearance: appearance
        )
    }
}
