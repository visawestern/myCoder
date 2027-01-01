import Foundation
import SwiftUI

package struct SplitToolInspectorView: View {
    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    /// Выборы пользователя по спойлерам окна (книга, п. 3.4); nil — без памяти
    /// (вью вне окна приложения).
    private let spoilers: ChatSpoilerStore?
    /// A row supplies its owned history reader; there is no shared fallback.
    private let resultReader: (@MainActor (ToolResultReadReceipt) -> String?)?
    private let eligibleResultParts: [String: ToolResultPartIdentity]
    private let snapshotID: UUID?
    package let steps: [ToolCallInspectorStep]
    package let messageID: String
    private let messageActionSessionID: String?
    @Environment(\.chatExportWindowID) private var messageActionWindowID
    /// Жив ли ход сообщения (`!message.isFinished`), а не только текстовый
    /// стриминг: между итерациями тулов текстовый флаг падает, а ход идёт.
    package let isMessageLive: Bool
    /// Стабильный ключ выбора пользователя (сообщение + сегмент).
    package let spoilerID: String
    /// Раскрытие: зеркало эффективного состояния. Источник правды после
    /// касания пользователя — `ChatSpoilerStore` (память, не UserDefaults):
    /// переживает пересоздание вью, не переживает перезапуск/вход в чат.
    @State private var isExpanded: Bool
    @State private var selectedStepID: String?
    /// Подгруженные результаты тулов (память → БД). Загружается только
    /// показанный шаг; остальные шаги не читаются из БД.
    @State private var resultMemo: [ToolResultReadReceipt: String] = [:]
    @State private var loadingReceipts: Set<ToolResultReadReceipt> = []
    @State private var attemptedReceipts: Set<ToolResultReadReceipt> = []

    package init(
        steps: [ToolCallInspectorStep],
        messageID: String,
        isMessageLive: Bool,
        initiallyExpanded: Bool = false,
        messageActionSessionID: String? = nil,
        spoilerID: String? = nil,
        spoilers: ChatSpoilerStore? = nil,
        eligibleResultParts: [String: ToolResultPartIdentity] = [:],
        snapshotID: UUID? = nil,
        resultReader: (@MainActor (ToolResultReadReceipt) -> String?)? = nil
    ) {
        self.spoilers = spoilers
        self.resultReader = resultReader
        self.eligibleResultParts = eligibleResultParts
        self.snapshotID = snapshotID
        self.steps = steps
        self.messageID = messageID
        self.messageActionSessionID = messageActionSessionID
        self.isMessageLive = isMessageLive
        self.spoilerID = spoilerID ?? "\(messageID)#tools"
        // Нетронутый спойлер: активный тул живого хода раскрыт, пока в него
        // пишется, и сам закрывается по завершении шага (директива
        // 2026-12-07); в истории закрыт; тронутый — как решил пользователь.
        _isExpanded = State(initialValue: ChatSpoilerStateLogic.isExpanded(
            userValue: spoilers?.userValue(for: self.spoilerID),
            isActiveDefault: initiallyExpanded || ToolCallInspectorLogic.isActive(
                isLive: isMessageLive,
                steps: steps
            )
        ))
    }

    /// - Input: an existing row action selected in this inspector.
    /// - Output: none.
    /// - What: sends only to the row's original window and chat.
    /// - Dependencies: ChatMessageActionScope.
    private func postMessageAction(_ name: Notification.Name) {
        guard let scope = ChatMessageActionScope(windowID: messageActionWindowID, sessionID: messageActionSessionID),
              let request = scope.request(name, messageID: messageID) else { return }
        NotificationCenter.default.post(request)
    }

    /// Записать выбор пользователя единым путём (шапка и «Свернуть»).
    ///
    /// - Input: `value` — новое раскрытие.
    /// - Output: нет.
    /// - What: пишет в `ChatSpoilerStore` и анимирует зеркало.
    /// - Dependencies: `ChatSpoilerStore`.
    private func setUserExpanded(_ value: Bool) {
        spoilers?.setExpanded(value, spoilerID: spoilerID)
        withAnimation(SpoilerExpandLogic.animation) { isExpanded = value }
    }

    /// The detail and Copy consume only individually verified steps.
    private var displayedSteps: [ToolCallInspectorStep] {
        ToolResultReadLogic.projectMemo(onto: steps, eligible: eligibleResultParts,
                                        snapshotID: snapshotID, memo: resultMemo)
    }

    private var selectedStep: ToolCallInspectorStep? {
        displayedSteps.first(where: { $0.id == selectedStepID }) ?? displayedSteps.first
    }

    private var isComplete: Bool {
        ToolCallInspectorLogic.isComplete(steps)
    }

    /// Есть ли ошибочный шаг: шапка честно показывает ошибку, а не зелёное
    /// «Завершено» (owner report 2026-12-07: битый JSON помечался успешным).
    private var hasFailure: Bool {
        ToolCallInspectorLogic.hasFailure(steps)
    }

    /// Суффикс закрытой шапки: первая строка аргументов первого шага.
    /// Аргументы уже в памяти шага — загрузка результата ради превью
    /// не запускается никогда.
    private var headerPreviewSuffix: String {
        guard let first = steps.first else { return "" }
        return SpoilerHeaderPreviewLogic.headerSuffix(
            isExpanded: isExpanded,
            preview: SpoilerHeaderPreviewLogic.firstLine(of: argumentsText(for: first))
        )
    }

    /// Активный тул: ход жив и хотя бы один шаг ещё не завершён.
    /// Нетронутый такой спойлер раскрыт, пока пишется, и закрывается сам
    /// по завершении; тронутый пользователем держится как он решил и
    /// автоматикой больше не управляется (owner directive 2026-12-07).
    private var isActive: Bool {
        ToolCallInspectorLogic.isActive(
            isLive: isMessageLive,
            steps: steps
        )
    }

    /// Only the selected, open step can schedule a read. Use the original
    /// step, not one already decorated with a memoized result.
    private var selectedReadReceipt: ToolResultReadReceipt? {
        guard isExpanded,
              let step = steps.first(where: { $0.id == selectedStepID }) ?? steps.first else { return nil }
        return ToolResultReadLogic.receipt(for: step, eligible: eligibleResultParts, snapshotID: snapshotID)
    }

    /// - Input: identity of a currently selected lite result.
    /// - Output: updates only the memo slot for that receipt.
    /// - What: stale completions are cancelled by SwiftUI and ignored by the display projection.
    /// - Dependencies: `resultReader`, `ToolResultReadReceipt`.
    @MainActor
    private func loadSelectedResult(_ receipt: ToolResultReadReceipt?) {
        guard !Task.isCancelled, let receipt, receipt == selectedReadReceipt,
              !attemptedReceipts.contains(receipt), !loadingReceipts.contains(receipt) else { return }
        loadingReceipts.insert(receipt)
        defer { loadingReceipts.remove(receipt) }
        let result = resultReader?(receipt)
        guard !Task.isCancelled, receipt == selectedReadReceipt else { return }
        if let result { resultMemo[receipt] = result }
        attemptedReceipts.insert(receipt)
    }

    /// - Input: current eligible parts or read snapshot changed.
    /// - Output: discards invalid memo slots without resetting disclosure or selection.
    /// - What: the memo cannot grow with history reloads and keeps only current owned receipts.
    /// - Dependencies: `ToolResultReadReceipt`, `eligibleResultParts`, `snapshotID`.
    @MainActor
    private func pruneResultMemo() {
        let current = Set(eligibleResultParts.values)
        let retained = resultMemo.filter { $0.key.snapshotID == snapshotID && current.contains($0.key.part) }
        if retained.count != resultMemo.count { resultMemo = retained }
        let attempted = attemptedReceipts.filter { $0.snapshotID == snapshotID && current.contains($0.part) }
        if attempted.count != attemptedReceipts.count { attemptedReceipts = attempted }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button(action: {
                    // Выбор пользователя работает и при активной генерации:
                    // открыл/закрыл — дальше так и остаётся (owner report
                    // 2026-12-06 перекрывает прежний запрет сворачивания).
                    setUserExpanded(!isExpanded)
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .interfaceFont(size: 10, weight: .semibold)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 10)
                        Image(systemName: "wrench.and.screwdriver")
                            .interfaceFont(size: 11)
                        // Закрыт: заголовок + первая строка аргументов
                        // первого шага (уже в памяти — БД ради превью
                        // не трогаем). Открыт: только заголовок.
                        Text(ToolCallInspectorLogic.headerTitle(for: steps)
                            + headerPreviewSuffix)
                            .interfaceFont(size: 12, weight: .medium, design: .monospaced)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    // Цвет текста спойлера тулов — как у спойлера
                    // рассуждений (owner request 2026-12-14).
                    .foregroundColor(Color.mimo.thinking)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HandCursorButtonStyle())

                Spacer(minLength: 4)

                if isExpanded {
                    HStack(spacing: 4) {
                        Text(isComplete
                            ? (hasFailure ? L.t(AppLocalizationKey.locGoalError) : L.t(AppLocalizationKey.locCompleted))
                            : L.t(AppLocalizationKey.locRunning))
                            .interfaceFont(size: 10, weight: .medium)
                        if isComplete {
                            Image(systemName: hasFailure ? "xmark.circle.fill" : "checkmark.circle.fill")
                                .interfaceFont(size: 10)
                        } else {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.6)
                        }
                    }
                    .foregroundColor(isComplete
                        ? (hasFailure ? Color.mimo.error : Color.mimo.success)
                        : Color.mimo.thinking)

                    MessageActionButton(
                        icon: "stop.fill",
                        tooltip: "Stop"
                    ) {
                        guard let environment else { return }
                        WindowGenerationStopNotification.post(to: environment)
                    }
                    .disabled(!isMessageLive || environment == nil)
                    .opacity(isMessageLive ? 1 : 0.45)

                    MessageActionButton(
                        icon: "arrow.counterclockwise",
                        tooltip: "Retry"
                    ) {
                        postMessageAction(.retryMessage)
                    }
                } else if isComplete {
                    Image(systemName: hasFailure ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .interfaceFont(size: 10)
                        .foregroundColor(hasFailure ? Color.mimo.error : Color.mimo.success)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            if isExpanded, let selectedStep {
                Divider()

                ToolInspectorResizableColumns { sidebarWidth in
                    HStack(alignment: .top, spacing: 0) {
                        // Список шагов — отдельная вертикальная поверхность,
                        // чтобы много шагов не обрезалось. Но у АКТИВНОГО тула
                        // вложенного скролла нет: он перехватывал колесо и не
                        // давал чату прокручиваться, пока модель работает.
                        Group {
                            if isActive {
                                stepList(selected: selectedStep)
                            } else {
                                ScrollView(.vertical, showsIndicators: false) {
                                    stepList(selected: selectedStep)
                                }
                            }
                        }
                        .frame(width: sidebarWidth.wrappedValue, alignment: .top)
                        .frame(minHeight: 120, maxHeight: isActive ? nil : 320, alignment: .top)
                        .background(Color.mimo.surface.opacity(0.55))

                        ColumnResizeHandle(width: sidebarWidth)

                        Group {
                            if isActive {
                                inspectorDetail(for: selectedStep)
                            } else {
                                ScrollView {
                                    inspectorDetail(for: selectedStep)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 120, maxHeight: isActive ? nil : 320)
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    Button {
                        setUserExpanded(false)
                    } label: {
                        Label(L.t(AppLocalizationKey.locCollapse), systemImage: "chevron.up")
                            .interfaceFont(size: 11, weight: .medium)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .foregroundColor(Color.mimo.textSecondary)

                    Spacer(minLength: 0)

                    inspectorAction(icon: "doc.on.doc", title: L.t(AppLocalizationKey.locCopyAll)) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            ToolCallInspectorLogic.copyText(for: displayedSteps),
                            forType: .string
                        )
                    }
                    inspectorAction(icon: "arrow.counterclockwise", title: L.t(AppLocalizationKey.locRetry)) {
                        postMessageAction(.retryMessage)
                    }
                    inspectorAction(icon: "pencil", title: L.t(AppLocalizationKey.locEdit)) {
                        postMessageAction(.editMessage)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Color.mimo.surface.opacity(0.55))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.mimo.codeBg)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.mimo.border.opacity(0.55), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .animation(SpoilerExpandLogic.animation, value: isExpanded)
        .onAppear {
            if selectedStepID == nil {
                selectedStepID = steps.first?.id
            }
        }
        .task(id: selectedReadReceipt) { @MainActor [receipt = selectedReadReceipt] in
            loadSelectedResult(receipt)
        }
        .onChange(of: snapshotID) { _, _ in pruneResultMemo() }
        .onChange(of: eligibleResultParts) { _, _ in pruneResultMemo() }
        .onChange(of: isActive) { _, active in
            // Нетронутый следует за активностью; тронутый пользователем —
            // не трогаем: он сам не закрывается и не открывается. Присваиваем
            // только при смене: лишняя инвалидация на каждой перерисовке
            // соседних строк давала самоподдерживающийся цикл обновлений.
            if spoilers?.userValue(for: spoilerID) == nil,
               isExpanded != active {
                isExpanded = active
            }
        }
    }

    /// Список шагов без собственной прокрутки — используется, когда тул
    /// активен: вложенный скролл перехватывал колесо у чата.
    ///
    /// - Input: выбранный шаг (подсветка).
    /// - Output: список кнопок шагов.
    /// - What: выбор шага пишет selectedStepID.
    /// - Dependencies: `inspectorStepRow`.
    private func stepList(selected: ToolCallInspectorStep) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                Button {
                    selectedStepID = step.id
                } label: {
                    inspectorStepRow(
                        number: index + 1,
                        step: step,
                        isSelected: step.id == selected.id
                    )
                }
                .buttonStyle(HandCursorButtonStyle())
            }
        }
        .padding(.bottom, 10)
    }

    /// Содержимое правой панели: аргументы и результат выбранного шага.
    ///
    /// - Input: шаг инспектора.
    /// - Output: аргументы + результат (или состояния загрузки/недоступности).
    /// - What: результат лениво подгружается из БД при сворачивании.
    /// - Dependencies: `detailBlock`, `resultDetailBlock`, `ToolCallRequestLogic`.
    private func inspectorDetail(for step: ToolCallInspectorStep) -> some View {
        let receipt = selectedReadReceipt
        return VStack(alignment: .leading, spacing: 12) {
            detailBlock(
                label: L.t(AppLocalizationKey.locArguments),
                value: argumentsText(for: step)
            )

            // Результат: уже загруженный или подгруженный лениво. После
            // завершённой попытки без результата — «недоступен», а не
            // вечная загрузка (owner report 2026-12-06).
            if let result = ToolCallRequestLogic.displayResult(
                for: step,
                results: [:]
            ), !result.isEmpty {
                Divider()
                resultDetailBlock(label: L.t(AppLocalizationKey.locResult), value: result)
            } else if (receipt.map(attemptedReceipts.contains) ?? false)
                || (step.result == nil && step.hasStoredResult && receipt == nil) {
                Divider()
                Text(L.t(AppLocalizationKey.locResultUnavailable))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            } else if (receipt.map(loadingReceipts.contains) ?? false)
                || ToolCallRequestLogic.isPending(step, results: [:]) {
                Divider()
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                    Text(L.t(AppLocalizationKey.locLoadingResult))
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            } else if ToolCallRequestLogic.isUnavailable(step, results: [:]) {
                Divider()
                Text(L.t(AppLocalizationKey.locResultUnavailable))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }

    /// - Input: номер, шаг, выбран ли.
    /// - Output: строка шага инспектора.
    /// - What: номер, имя, статусная иконка/прогресс и подсветка выбора.
    /// - Dependencies: `ToolCallInspectorLogic`, `Color.mimo`.
    private func inspectorStepRow(
        number: Int,
        step: ToolCallInspectorStep,
        isSelected: Bool
    ) -> some View {
        HStack(spacing: 8) {
            Text(String(number))
                .interfaceFont(size: 10, weight: .medium)
                .frame(width: 14)
            Text(step.name.capitalized)
                .interfaceFont(size: 11, weight: .medium)
                .lineLimit(1)
            Spacer(minLength: 4)
            if ToolCallInspectorLogic.isFailed(step) {
                Image(systemName: "xmark.circle.fill")
                    .interfaceFont(size: 9)
                    .foregroundColor(Color.mimo.error)
            } else if ToolCallInspectorLogic.isComplete([step]) {
                Image(systemName: "checkmark.circle.fill")
                    .interfaceFont(size: 9)
                    .foregroundColor(Color.mimo.success)
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.55)
            }
        }
        .foregroundColor(Color.mimo.thinking)
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(isSelected ? Color.mimo.brand.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
    }

    /// Результат с возможным скриншотом: маркер `ATTACHED_IMAGE:` в конце
    /// текста (browser_fetch screenshot=true) рисуется картинкой, а не
    /// base64-простынёй (owner 14.12).
    @ViewBuilder
    /// - Input: `label` — String, `value` — String
    /// - Output: some View
    /// - What: Результат с возможным скриншотом: маркер `ATTACHED_IMAGE:` в конце текста (browser_fetch screenshot=true) рисуется картинкой, а не base64-простынёй (owner 14.12).
    /// - Dependencies: `View`, `ToolCallPresentationLogic.formattedResult`, `VStack`, `Image`, `RoundedRectangle`
    private func resultDetailBlock(label: String, value: String) -> some View {
        let formatted = ToolCallPresentationLogic.formattedResult(value)
        if let split = Self.splitAttachedImage(formatted) {
            VStack(alignment: .leading, spacing: 8) {
                if !split.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    detailBlock(label: label, value: split.text)
                }
                Image(nsImage: split.image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            detailBlock(label: label, value: formatted)
        }
    }

    /// Делит результат по маркеру ATTACHED_IMAGE (последнее вхождение):
    /// текст до маркера + картинка из base64 после него.
    /// - Input: `result` — String
    /// - Output: (text: String, image: NSImage)?
    /// - What: Делит результат по маркеру ATTACHED_IMAGE (последнее вхождение): текст до маркера + картинка из base64 после него.
    /// - Dependencies: `NSImage`, `ATTACHED_IMAGE`, `ProjectWebToolExecutor.parseAttachedImage`
    package static func splitAttachedImage(_ result: String) -> (text: String, image: NSImage)? {
        guard let range = result.range(of: "ATTACHED_IMAGE:", options: .backwards) else { return nil }
        let head = String(result[..<range.lowerBound])
        let tail = String(result[range.lowerBound...])
        guard let parsed = ProjectWebToolExecutor.parseAttachedImage(from: tail),
              let image = NSImage(data: parsed.data) else { return nil }
        return (head, image)
    }

    /// - Input: подпись и значение.
    /// - Output: блок деталей.
    /// - What: подпись + переносимый по словам текст без горизонтального скролла.
    /// - Dependencies: `Color.mimo`, `interfaceFont`.
    private func detailBlock(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .interfaceFont(size: 11, weight: .semibold)
                .foregroundColor(Color.mimo.textMuted)

            // Перенос по словам внутри ширины спойлера. Горизонтальный
            // ScrollView + fixedSize(horizontal: true) печатали длинный JSON
            // одной строкой за границей панели (owner report 2026-12-03).
            Text(value)
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(Color.mimo.thinking)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}
