import SwiftUI
package struct RouteChipsView: View {
    package let chips: [String]

    package var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(chips, id: \.self) { chip in
                    Text(RoutedTurnLogic.displayChip(chip))
                        .help(chip)
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.mimo.surface.opacity(0.7))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().stroke(Color.mimo.border, lineWidth: 0.5)
                        )
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

package struct ColumnResizeHandle: View {
    @Binding package var width: Double
    package var minWidth: Double = 80
    package var maxWidth: Double = 420
    @State private var dragStartWidth: Double?
    @State private var hovering = false

    package var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 9)
            .contentShape(Rectangle())
            .overlay(
                Rectangle()
                    .fill(hovering ? Color.mimo.brand.opacity(0.6) : Color.mimo.border.opacity(0.7))
                    .frame(width: 1)
            )
            .onHover { inside in
                hovering = inside
                if inside {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if dragStartWidth == nil {
                            dragStartWidth = width
                        }
                        width = min(max(dragStartWidth! + value.translation.width, minWidth), maxWidth)
                    }
                    .onEnded { _ in
                        dragStartWidth = nil
                    }
            )
    }
}

package struct SplitToolInspectorView: View {
    /// Выборы пользователя по спойлерам окна (книга, п. 3.4); nil — без памяти
    /// (вью вне окна приложения).
    private let spoilers: ChatSpoilerStore?
    /// Сервисы окна: RAM-хранилище результатов инструментов.
    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    package let steps: [ToolCallInspectorStep]
    package let messageID: String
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
    @State private var loadedResults: [String: String] = [:]
    @State private var loadingKeys: Set<String> = []
    @State private var attemptedKeys: Set<String> = []
    @AppStorage("com.mycoder.toolInspector.sidebarWidth") private var inspectorSidebarWidth: Double = 120

    package init(
        steps: [ToolCallInspectorStep],
        messageID: String,
        isMessageLive: Bool,
        initiallyExpanded: Bool = false,
        spoilerID: String? = nil,
        spoilers: ChatSpoilerStore? = nil
    ) {
        self.spoilers = spoilers
        self.steps = steps
        self.messageID = messageID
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

    /// Шаги с подмешанными подгруженными результатами.
    private var displayedSteps: [ToolCallInspectorStep] {
        ToolCallRequestLogic.merge(results: loadedResults, into: steps)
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

    /// Ленивая загрузка показанного шага (owner report 2026-12-06):
    /// грузится только выбранный тул, остальные шаги БД не трогают.
    /// Вызывается из onAppear/onChange: вью, созданное уже раскрытым,
    /// тоже подгружает результат (раньше висел вечный «Загружаем…»).
    ///
    /// - Input: нет (берёт `selectedStep`).
    /// - Output: нет.
    /// - What: недостающие ключи выбранного шага — в загрузку; результат
    ///   кэшируется `ToolResultStore`, промах помечается attempted.
    /// - Dependencies: `ToolCallRequestLogic`, `ToolResultLoader`.
    private func ensureLoadedSelected() {
        guard isExpanded, let step = selectedStep else { return }
        loadMissingResults(for: [step])
    }

    /// Догрузить результаты переданных шагов, которых ещё нет.
    ///
    /// - Input: `stepsToLoad` — шаги (обычно один показанный).
    /// - Output: нет.
    /// - What: ключи без результата и без попытки загрузки → один запрос
    ///   `ToolResultLoader`, слияние в `loadedResults`.
    /// - Dependencies: `ToolCallRequestLogic`, `ToolResultLoader`.
    private func loadMissingResults(for stepsToLoad: [ToolCallInspectorStep]) {
        let merged = ToolCallRequestLogic.merge(results: loadedResults, into: stepsToLoad)
        let keys = ToolCallRequestLogic.keysToLoad(merged)
            .filter { !attemptedKeys.contains($0) && !loadingKeys.contains($0) }
        guard !keys.isEmpty else { return }
        loadingKeys.formUnion(keys)
        let store = environment?.toolResults ?? ToolResultStore()
        Task { @MainActor in
            let loaded = ToolResultLoader.load(for: stepsToLoad, store: store)
            loadedResults.merge(loaded) { _, new in new }
            attemptedKeys.formUnion(keys)
            loadingKeys.subtract(keys)
        }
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
                        NotificationCenter.default.post(name: .stopGeneration, object: nil)
                    }
                    .disabled(!isMessageLive)
                    .opacity(isMessageLive ? 1 : 0.45)

                    MessageActionButton(
                        icon: "arrow.counterclockwise",
                        tooltip: "Retry"
                    ) {
                        NotificationCenter.default.post(
                            name: .retryMessage,
                            object: nil,
                            userInfo: ["messageId": messageID]
                        )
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
                    .frame(width: inspectorSidebarWidth, alignment: .top)
                    .frame(minHeight: 120, maxHeight: isActive ? nil : 320, alignment: .top)
                    .background(Color.mimo.surface.opacity(0.55))

                    ColumnResizeHandle(width: $inspectorSidebarWidth)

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
                        NotificationCenter.default.post(
                            name: .retryMessage,
                            object: nil,
                            userInfo: ["messageId": messageID]
                        )
                    }
                    inspectorAction(icon: "pencil", title: L.t(AppLocalizationKey.locEdit)) {
                        NotificationCenter.default.post(
                            name: .editMessage,
                            object: nil,
                            userInfo: ["messageId": messageID]
                        )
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
            // Вью могло создаться уже раскрытым (восстановилось из store):
            // onChange при этом не срабатывает — грузим из onAppear.
            ensureLoadedSelected()
        }
        .onChange(of: isExpanded) { _, expanded in
            if expanded { ensureLoadedSelected() }
        }
        .onChange(of: selectedStepID) { _, _ in
            ensureLoadedSelected()
        }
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
        VStack(alignment: .leading, spacing: 12) {
            detailBlock(
                label: L.t(AppLocalizationKey.locArguments),
                value: argumentsText(for: step)
            )

            // Результат: уже загруженный или подгруженный лениво. После
            // завершённой попытки без результата — «недоступен», а не
            // вечная загрузка (owner report 2026-12-06).
            if let result = ToolCallRequestLogic.displayResult(
                for: step,
                results: loadedResults
            ), !result.isEmpty {
                Divider()
                resultDetailBlock(label: L.t(AppLocalizationKey.locResult), value: result)
            } else if attemptedKeys.contains(ToolCallRequestLogic.storageKey(for: step)) {
                Divider()
                Text(L.t(AppLocalizationKey.locResultUnavailable))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            } else if loadingKeys.contains(ToolCallRequestLogic.storageKey(for: step))
                || ToolCallRequestLogic.isPending(step, results: loadedResults) {
                Divider()
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                    Text(L.t(AppLocalizationKey.locLoadingResult))
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            } else if ToolCallRequestLogic.isUnavailable(step, results: loadedResults) {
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
