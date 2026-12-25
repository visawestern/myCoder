import SwiftUI
import AppKit
import MyCoderCore
import MyCoderServicesLogging

/// Вид строки консоли по её маркеру — от него зависит цвет.
package enum ChatConsoleLineKind: Hashable {
    case request, reply, warning, error, tool, normal

    /// - Input: текст строки консоли.
    /// - Output: вид строки.
    /// - What: explicit markers take priority over the existing plain host event formats.
    /// - Dependencies: isWriteByteReport.
    package static func of(_ text: String) -> ChatConsoleLineKind {
        // Маркеры вроде «⚠︎» несут невидимый селектор варианта (U+FE0E):
        // сравнение графем `hasPrefix("⚠")` их не узнаёт — берём первый скаляр.
        let head = text.trimmingCharacters(in: .whitespaces)
        switch head.unicodeScalars.first.map(Character.init) {
        case "→": return .request
        case "←": return .reply
        case "⚠", "✂", "⏸": return .warning
        case "✗": return .error
        case "⚙", "✓", "⏵": return .tool
        default:
            if head == "Incomplete tool JSON. No calls executed." { return .warning }
            if isWriteByteReport(head) { return .tool }
            return head.lowercased().contains("error") ? .error : .normal
        }
    }

    /// - Input: an unmarked console line after whitespace trimming.
    /// - Output: whether it matches the legacy host write byte-count record.
    /// - What: recognizes only the exact prefix and an ASCII decimal count, not prose about a write.
    /// - Dependencies: none.
    private static func isWriteByteReport(_ line: String) -> Bool {
        let prefix = "write_file bytes="
        guard line.hasPrefix(prefix) else { return false }
        let count = line.dropFirst(prefix.count)
        return !count.isEmpty && count.utf8.allSatisfy { (48...57).contains($0) }
    }
}

/// Консоль чата — отдельная панель у правого края окна (owner 2026-12-15):
/// «хакерский» терминал — чёрный фон, зелёный моноширинный текст, мигающий
/// курсор. Показывает строки `GenerationLogStore` открытого чата (и хвост
/// файла прошлых запусков с меткой «до перезапуска», п. 7.2), фильтр
/// `grep>`, чипы по виду строки, копирование, очистку, открытие файла лога
/// и живой статус ошибки/повтора.
/// Палитра фиксированная (не следует теме) — это и есть стиль консоли.
package struct ChatConsolePanel: View {
    @EnvironmentObject package var appState: AppState
    @Environment(WorkspaceConsolePlacementPresentation.self) private var scenePlacement: WorkspaceConsolePlacementPresentation?
    @Environment(WorkspacePanelVisibilityPresentation.self) private var scenePanelVisibility: WorkspacePanelVisibilityPresentation?
    @ObservedObject private var store: GenerationLogStore
    private let console: ChatConsole
    private let sessionID: String
    /// Единое состояние хода (книга, п. 4.3): фаза рядом со статусом.
    /// Фазы хода приложения (`@Observable`: смена фазы перерисует панель).
    private var phases: TurnPhaseCenter { appState.environment.turnPhases }
    private var panelLayout: any WorkspacePanelVisibilityBacking {
        WorkspacePanelVisibilityPresentation.resolved(scenePanelVisibility, fallback: appState.layout)
    }
    private var placement: ConsolePlacement { scenePlacement?.resolved(persisted: appState.consolePlacement) ?? appState.consolePlacement }
    @State private var filters: ChatConsoleFilters

    package init(console: ChatConsole, sessionID: String) {
        self.console = console
        self.sessionID = sessionID
        self._store = ObservedObject(wrappedValue: console.store)
        self._filters = State(initialValue: ChatConsoleFilters(sessionID: sessionID))
    }

    private static let background = Color(red: 0.02, green: 0.04, blue: 0.02)
    private static let green = Color(red: 0.22, green: 1.0, blue: 0.42)
    private static let dim = Color(red: 0.12, green: 0.48, blue: 0.23)
    private static let amber = Color(red: 1.0, green: 0.69, blue: 0.0)
    private static let red = Color(red: 1.0, green: 0.33, blue: 0.33)
    private static let cyan = Color(red: 0.35, green: 0.95, blue: 0.95)

    /// - Input: тон статуса.
    /// - Output: цвет консоли.
    /// - What: ok зелёный, waiting янтарный, error красный, idle тусклый.
    /// - Dependencies: палитра консоли.
    private func color(for tone: ChatConsoleViewLogic.StatusTone) -> Color {
        switch tone {
        case .ok: return Self.green
        case .waiting: return Self.amber
        case .idle: return Self.dim
        }
    }
    package var allEntries: [GenerationLogEntry] { store.entries(sessionID: sessionID) }
    private var activeFilters: ChatConsoleFilters { filters.scoped(to: sessionID) }
    private var visibleEntries: [GenerationLogEntry] {
        let current = activeFilters
        return ChatConsoleViewLogic.filtered(allEntries, query: current.query, kinds: current.kinds)
    }

    package var body: some View {
        VStack(spacing: 0) {
            header
            filterBar
            kindChips
            Rectangle().fill(Self.dim.opacity(0.5)).frame(height: 1)
            lines
            Rectangle().fill(Self.dim.opacity(0.5)).frame(height: 1)
            statusLine
        }
        .background(Self.background)
        .accessibilityIdentifier("chatConsolePanel")
        .onChange(of: sessionID) { _, _ in filters = activeFilters }
        .task(id: sessionID) { [sessionID] in await console.loadPreviousRun(sessionID: sessionID) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(verbatim: "▌chat://console")
                .interfaceFont(size: 12, weight: .bold, design: .monospaced)
                .foregroundColor(Self.green)
            Text("[\(allEntries.count)]")
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(Self.dim)
            Spacer(minLength: 0)
            consoleButton("doc.text.magnifyingglass", help: L.t("Open log file"), action: openLogFile)
                .disabled(sessionID.isEmpty)
                .accessibilityIdentifier("chatConsoleOpenLogFile")
            consoleButton(placement.toggleIcon,
                          help: L.t("Move the console: %@", placement.toggled.label),
                          action: moveConsolePlacement)
                .accessibilityIdentifier("chatConsolePlacement")
            consoleButton("doc.on.doc", help: L.t(AppLocalizationKey.locCopyAll), action: copyAll)
                .disabled(allEntries.isEmpty)
            consoleButton("trash", help: L.t("Clear"), action: { store.clear(sessionID: sessionID) })
                .disabled(allEntries.isEmpty)
            consoleButton("xmark", help: L.t("Close"), action: { panelLayout.consoleVisible = false })
                .accessibilityIdentifier("chatConsoleClose")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    /// - Input: the local console move button.
    /// - Output: this window moves; existing saved preference still updates.
    /// - What: does not change console visibility, chat or another mounted scene.
    /// - Dependencies: scene placement and the original application preference.
    private func moveConsolePlacement() {
        if let scenePlacement {
            scenePlacement.move(persisted: appState.consolePlacement) { appState.consolePlacement = $0 }
        } else {
            appState.consolePlacement = appState.consolePlacement.toggled
        }
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            Text(verbatim: "grep>")
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(Self.dim)
            TextField("", text: Binding(
                get: { activeFilters.query },
                set: {
                    var current = activeFilters
                    current.query = $0
                    filters = current
                }
            ))
                .textFieldStyle(.plain)
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(Self.green)
                .accessibilityLabel(L.t("Filter…"))
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    private var kindChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(ChatConsoleViewLogic.filterKinds, id: \.self) { kind in
                    chip(kind)
                }
            }
            .padding(.horizontal, 10)
        }
        .padding(.bottom, 6)
    }

    /// - Input: вид строки. - Output: чип-переключатель фильтра.
    /// - What: выбранный чип залит цветом вида; нажатие добавляет/убирает вид.
    /// - Dependencies: `ChatConsoleViewLogic.chipTitle`, `HandCursorButtonStyle`.
    private func chip(_ kind: ChatConsoleLineKind) -> some View {
        let selected = activeFilters.kinds.contains(kind)
        let title = ChatConsoleViewLogic.chipTitle(kind)
        return Button {
            var current = activeFilters
            current.kinds.formSymmetricDifference([kind])
            filters = current
        } label: {
            Text(title)
                .interfaceFont(size: 10, design: .monospaced)
                .foregroundColor(selected ? Self.background : color(for: kind))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 3).fill(selected ? color(for: kind) : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Self.dim, lineWidth: 1))
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var lines: some View {
        let entries = visibleEntries
        if entries.isEmpty {
            VStack {
                Text(allEntries.isEmpty ? "$ " + L.t("No events") : "$ grep: " + L.t("No events"))
                    .interfaceFont(size: 11, design: .monospaced)
                    .foregroundColor(Self.dim)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(10)
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(ChatConsoleViewLogic.rows(entries)) { row in
                        rowView(row)
                    }
                }
                .padding(10)
            }
            // Не вызываем scrollTo(id) синхронно при монтировании: SwiftUI
            // тогда вычисляет путь до последней строки на главном потоке.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .id(sessionID)
        }
    }

    /// - Input: строка списка. - Output: разделитель или строка лога.
    /// - What: разделитель «до перезапуска»/«этот запуск» — тусклый текст.
    /// - Dependencies: `ChatConsoleRow`, `line`.
    @ViewBuilder
    private func rowView(_ row: ChatConsoleRow) -> some View {
        switch row {
        case .marker(let marker):
            Text(marker.text)
                .interfaceFont(size: 10, design: .monospaced)
                .foregroundColor(Self.dim)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
        case .line(let entry):
            line(entry)
        }
    }

    /// - Input: запись лога. - Output: строка «время текст» нужного цвета.
    /// - What: моноширинная строка с выделением текста; строка прошлого
    ///   запуска приглушена и показывает штамп с датой.
    /// - Dependencies: `ChatConsoleLineKind`.
    private func line(_ entry: GenerationLogEntry) -> some View {
        let stamp = GenerationLogLogic.stamp(entry.date)
        return HStack(alignment: .top, spacing: 6) {
            Text(entry.fromPreviousRun ? Substring(stamp) : stamp.suffix(12))
                .interfaceFont(size: 10, design: .monospaced)
                .foregroundColor(Self.dim)
                .lineLimit(1)
            Text(entry.displayText)
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(color(for: ChatConsoleLineKind.of(entry.text)))
                .opacity(entry.fromPreviousRun ? 0.6 : 1)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var statusLine: some View {
        // Одно состояние хода (книга, п. 4.3): приоритет текста и тон решает
        // чистая логика, покрытая тестами.
        let status = ChatConsoleViewLogic.statusLine(
            phase: phases.phase(for: sessionID),
            retryStatus: store.status(sessionID: sessionID))
        return HStack(spacing: 4) {
            Text(status.text)
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(color(for: status.tone))
                .lineLimit(2)
            ChatConsoleCursor(color: Self.green)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    /// - Input: SF-символ, подсказка, действие. - Output: зелёная иконка-кнопка.
    /// - What: кнопка шапки консоли с подписью для VoiceOver. - Dependencies: `HandCursorButtonStyle`.
    private func consoleButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .interfaceFont(size: 11)
                .foregroundColor(Self.green)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    /// - Input: вид строки. - Output: цвет текста. - What: палитра терминала. - Dependencies: нет.
    private func color(for kind: ChatConsoleLineKind) -> Color {
        switch kind {
        case .request: return Self.cyan
        case .reply: return Self.green
        case .warning: return Self.amber
        case .error: return Self.red
        case .tool: return Self.green.opacity(0.8)
        case .normal: return Self.green.opacity(0.9)
        }
    }

    /// - Input: none. - Output: none.
    /// - What: копирует все строки чата в буфер обмена `штамп текст`.
    /// - Dependencies: AppKit `NSPasteboard`.
    private func copyAll() {
        let text = allEntries
            .map { "\(GenerationLogLogic.stamp($0.date)) \($0.displayText)" }
            .joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// - Input: none. - Output: none.
    /// - What: открывает файл лога чата в приложении по умолчанию; файла ещё
    ///   нет или открыть не удалось — системный сигнал.
    /// - Dependencies: `ChatConsole.logURL`, AppKit `NSWorkspace`, `NSSound`.
    private func openLogFile() {
        if let url = console.logURL(sessionID: sessionID),
           FileManager.default.fileExists(atPath: url.path),
           NSWorkspace.shared.open(url) {
            return
        }
        NSSound.beep()
    }
}

/// Keep periodic cursor state out of the console panel and its list of log rows.
private struct ChatConsoleCursor: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = true

    var body: some View {
        Text("█")
            .interfaceFont(size: 11, design: .monospaced)
            .foregroundColor(color)
            .opacity(visible ? 1 : 0)
            .accessibilityHidden(true)
            .task(id: reduceMotion) {
                await ChatConsoleCursorLogic.run(reduceMotion: reduceMotion) { visible = $0 }
            }
    }
}
