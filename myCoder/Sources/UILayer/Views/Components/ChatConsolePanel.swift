import SwiftUI

/// Вид строки консоли по её маркеру — от него зависит цвет.
package enum ChatConsoleLineKind: Equatable {
    case request, reply, warning, error, tool, normal

    /// - Input: текст строки консоли.
    /// - Output: вид строки.
    /// - What: по первому символу-маркеру (→ ← ⚠︎ ✂︎ ✗ ⚙︎ ✓ ⏸ ⏵); остальное — normal.
    /// - Dependencies: нет.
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
        default: return head.lowercased().contains("error") ? .error : .normal
        }
    }
}

/// Консоль чата — отдельная панель у правого края окна (owner 2026-12-15):
/// «хакерский» терминал — чёрный фон, зелёный моноширинный текст, мигающий
/// курсор. Показывает строки `GenerationLogStore` открытого чата, фильтр
/// `grep>`, копирование, очистку и живой статус ошибки/повтора.
/// Палитра фиксированная (не следует теме) — это и есть стиль консоли.
package struct ChatConsolePanel: View {
    @EnvironmentObject package var appState: AppState
    @ObservedObject private var store = GenerationLogStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filterText = ""
    @State private var cursorOn = true

    package init() {}

    private static let background = Color(red: 0.02, green: 0.04, blue: 0.02)
    private static let green = Color(red: 0.22, green: 1.0, blue: 0.42)
    private static let dim = Color(red: 0.12, green: 0.48, blue: 0.23)
    private static let amber = Color(red: 1.0, green: 0.69, blue: 0.0)
    private static let red = Color(red: 1.0, green: 0.33, blue: 0.33)
    private static let cyan = Color(red: 0.35, green: 0.95, blue: 0.95)

    private var sessionID: String { appState.selectedSession?.id ?? "" }
    private var allEntries: [GenerationLogEntry] { store.entries(sessionID: sessionID) }
    private var visibleEntries: [GenerationLogEntry] {
        GenerationLogLogic.filtered(allEntries, query: filterText)
    }

    package var body: some View {
        VStack(spacing: 0) {
            header
            filterBar
            Rectangle().fill(Self.dim.opacity(0.5)).frame(height: 1)
            lines
            Rectangle().fill(Self.dim.opacity(0.5)).frame(height: 1)
            statusLine
        }
        .background(Self.background)
        .accessibilityIdentifier("chatConsolePanel")
        .onChange(of: appState.selectedSession?.id) { _, _ in filterText = "" }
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
            consoleButton("doc.on.doc", help: L.t(AppLocalizationKey.locCopyAll), action: copyAll)
                .disabled(allEntries.isEmpty)
            consoleButton("trash", help: L.t("Clear"), action: { store.clear(sessionID: sessionID) })
                .disabled(allEntries.isEmpty)
            consoleButton("xmark", help: L.t("Close"), action: { appState.consoleVisible = false })
                .accessibilityIdentifier("chatConsoleClose")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            Text(verbatim: "grep>")
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(Self.dim)
            TextField("", text: $filterText)
                .textFieldStyle(.plain)
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(Self.green)
                .accessibilityLabel(L.t("Filter…"))
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var lines: some View {
        if visibleEntries.isEmpty {
            VStack {
                Text(allEntries.isEmpty ? "$ " + L.t("No events") : "$ grep: " + L.t("No events"))
                    .interfaceFont(size: 11, design: .monospaced)
                    .foregroundColor(Self.dim)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(10)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(visibleEntries) { entry in
                            line(entry).id(entry.id)
                        }
                    }
                    .padding(10)
                }
                .onAppear { scrollToLatest(proxy) }
                .onChange(of: visibleEntries.last?.id) { _, _ in scrollToLatest(proxy) }
            }
        }
    }

    /// - Input: запись лога. - Output: строка «время текст» нужного цвета.
    /// - What: моноширинная строка с выделением текста. - Dependencies: `ChatConsoleLineKind`.
    private func line(_ entry: GenerationLogEntry) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(GenerationLogLogic.stamp(entry.date).suffix(12))
                .interfaceFont(size: 10, design: .monospaced)
                .foregroundColor(Self.dim)
                .lineLimit(1)
            Text(entry.displayText)
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(color(for: ChatConsoleLineKind.of(entry.text)))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var statusLine: some View {
        HStack(spacing: 4) {
            Text(store.status(sessionID: sessionID) ?? (appState.isStreaming ? L.t("Running…") : L.t("Idle")))
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(store.status(sessionID: sessionID) == nil ? Self.dim : Self.amber)
                .lineLimit(2)
            Text("█")
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(Self.green)
                .opacity(cursorOn ? 1 : 0)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .task(id: reduceMotion) { await blink() }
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

    /// - Input: прокси списка. - Output: none.
    /// - What: держит хвост лога в виду, пока идут новые строки. - Dependencies: нет.
    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        guard let last = visibleEntries.last else { return }
        proxy.scrollTo(last.id, anchor: .bottom)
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

    /// - Input: none. - Output: none (до отмены задачи).
    /// - What: мигание курсора раз в 0.6 с; при «уменьшении движения» курсор горит.
    /// - Dependencies: `reduceMotion`.
    private func blink() async {
        guard !reduceMotion else { cursorOn = true; return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 600_000_000)
            cursorOn.toggle()
        }
    }
}
