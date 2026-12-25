import SwiftUI
import Darwin

package struct BottomPanelView: View {
    @EnvironmentObject package var appState: AppState
    @Environment(WorkspacePanelVisibilityPresentation.self) private var scenePanelVisibility: WorkspacePanelVisibilityPresentation?
    @State private var selectedTab = 0

    private var panelLayout: any WorkspacePanelVisibilityBacking {
        WorkspacePanelVisibilityPresentation.resolved(scenePanelVisibility, fallback: appState.layout)
    }

    
    package var body: some View {
        VStack(spacing: 0) {
            BottomTabBar(selectedTab: $selectedTab, onClose: { panelLayout.showTerminal = false })
                .environmentObject(appState)
                .environment(appState.environment)
                .environment(appState.uiServices)
            
            if selectedTab == 0 {
                TerminalView()
                    .environmentObject(appState)
                    .environment(appState.environment)
                    .environment(appState.uiServices)
            } else {
                GitPanelView()
            }
        }
        .background(Color.mimo.surface)
    }
}

package struct BottomTabBar: View {
    @EnvironmentObject package var appState: AppState
    @Binding package var selectedTab: Int
    package let onClose: () -> Void
    
    package var body: some View {
        HStack(spacing: 8) {
            BottomTabButton(
                title: AppLocalization.string(.terminalTab, language: appState.appLanguage),
                icon: "terminal",
                tag: 0,
                selectedTag: $selectedTab
            )
            BottomTabButton(
                title: AppLocalization.string(.gitTab, language: appState.appLanguage),
                icon: "command",
                tag: 1,
                selectedTag: $selectedTab
            )
            
            Spacer()
            
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .interfaceFont(size: 14)
                    .foregroundColor(Color.mimo.textMuted)
            }
            .buttonStyle(HandCursorButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.mimo.surface)
        .overlay(
            Rectangle()
                .fill(Color.mimo.border)
                .frame(height: 1),
            alignment: .bottom
        )
    }
}

package struct BottomTabButton: View {
    package let title: String
    package let icon: String
    package let tag: Int
    @Binding package var selectedTag: Int
    
    package var isActive: Bool {
        selectedTag == tag
    }
    
    package var body: some View {
        Button(action: { selectedTag = tag }) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .interfaceFont(size: 14)
                
                Text(title)
                    .interfaceFont(size: 12, weight: isActive ? .semibold : .regular)
            }
            .foregroundColor(isActive ? Color.mimo.brand : Color.mimo.textMuted)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isActive ? Color.mimo.brand.opacity(0.15) : Color.clear)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isActive ? Color.mimo.brand.opacity(0.4) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(HandCursorButtonStyle())
    }
}

package struct TerminalView: View {
    @EnvironmentObject package var appState: AppState
    @State private var command = ""
    @State private var output: [TerminalLine] = []
    @State private var isExecuting = false
    @State private var currentTask: Task<Void, Never>?
    @State private var executionStartTime: Date?

    private let timeoutSeconds: TimeInterval = 30
    private var language: AppLanguage { appState.appLanguage }

    private var terminalFont: Font {
        TerminalFontResolver.swiftUIFont(size: 12, settings: appState.settings)
    }

    package var body: some View {
        VStack(spacing: 0) {
            // Status bar
            HStack(spacing: 6) {
                if isExecuting {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.5)
                    Text(executionTimeLabel)
                        .interfaceFont(size: 9)
                        .foregroundColor(Color.mimo.cyan)
                        .monospacedDigit()
                }
                Spacer()
                if isExecuting {
                    Button(action: stopExecution) {
                        Image(systemName: "stop.fill")
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.error)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .help(L.t("Stop (⌃C)"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Color.mimo.surface.opacity(0.8))

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(output) { line in
                            Text(line.text)
                                .font(terminalFont)
                                .foregroundColor(line.color)
                                .textSelection(.enabled)
                        }
                        
                        if isExecuting {
                            HStack(spacing: 4) {
                                Text("⏳")
                                    .font(terminalFont)
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.5)
                            }
                            .id("cursor")
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(8)
                }
                .background(Color.mimo.codeBg)
                .onChange(of: output.count) { _, _ in
                    withAnimation(.linear(duration: 0.05)) {
                        proxy.scrollTo("cursor", anchor: .bottom)
                    }
                }
            }

            HStack(spacing: 0) {
                Text(isExecuting ? "" : "$ ")
                    .font(terminalFont)
                    .foregroundColor(Color.mimo.cyan)

                TextField("", text: $command)
                    .textFieldStyle(.plain)
                    .font(terminalFont)
                    .onSubmit(handleCommandSubmit)
                    .disabled(isExecuting)
            }
            .padding(8)
            .background(Color.mimo.surface)
        }
        .onAppear(perform: seedWelcomeLinesIfNeeded)
        .onChange(of: appState.settings.language) { _, _ in
            reseedWelcomeLines()
        }
    }

    private var executionTimeLabel: String {
        guard let start = executionStartTime else { return "" }
        let elapsed = Date().timeIntervalSince(start)
        let remain = max(0, timeoutSeconds - elapsed)
        // Show countdown in seconds
        return "\(Int(elapsed))s / \(Int(remain))s"
    }

    // MARK: - Welcome & Help

    /// - Input: нет.
    /// - Output: нет.
    /// - What: заполняет вывод приветствием только если он пуст.
    /// - Dependencies: `reseedWelcomeLines`.
    private func seedWelcomeLinesIfNeeded() {
        guard output.isEmpty else { return }
        reseedWelcomeLines()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: перезаполняет вывод приветственными строками терминала.
    /// - Dependencies: `AppLocalization`, `language`, `TerminalLine`.
    private func reseedWelcomeLines() {
        output = [
            TerminalLine(text: AppLocalization.string(.terminalWelcome, language: language), type: .system),
            TerminalLine(text: AppLocalization.string(.terminalHelpHint, language: language), type: .system),
            TerminalLine(text: "  sleep [seconds]  — Pause execution", type: .system),
            TerminalLine(text: "  clear — Clear screen", type: .system),
            TerminalLine(text: "", type: .system)
        ]
    }

    // MARK: - Command Handling

    /// - Input: нет.
    /// - Output: нет.
    /// - What: отбрасывает пустое/занятое, логирует команду и исполняет её.
    /// - Dependencies: `command`, `isExecuting`, `output`.
    private func handleCommandSubmit() {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isExecuting else { return }

        output.append(TerminalLine(text: "$ \(trimmed)", type: .command))
        command = ""

        if trimmed == "clear" {
            output.removeAll()
            return
        } else if trimmed == "help" {
            output.append(TerminalLine(text: AppLocalization.string(.terminalHelpOutput, language: language), type: .output))
            return
        }

        // Built-in sleep command
        if trimmed == "sleep" || trimmed.hasPrefix("sleep ") {
            let secondsStr = trimmed.dropFirst(6).trimmingCharacters(in: .whitespaces)
            let seconds = Double(secondsStr) ?? 1.0
            handleSleep(seconds: min(seconds, 30))
            return
        }

        // Async execution with timeout
        startAsyncExecution(command: trimmed)
    }

    // MARK: - Sleep (built-in, non-blocking)

    /// - Input: секунды.
    /// - Output: нет.
    /// - What: имитирует выполнение паузы с обновлением состояния.
    /// - Dependencies: `currentTask`, `executionStartTime`, `isExecuting`.
    private func handleSleep(seconds: Double) {
        isExecuting = true
        executionStartTime = Date()

        currentTask = Task {
            let safeSeconds = min(max(seconds, 0.1), 30)
            let interval = 0.1
            var elapsed = 0.0

            while elapsed < safeSeconds, !Task.isCancelled {
                appendLine("⏳ Sleeping... \(String(format: "%.1f", safeSeconds - elapsed))s remaining", type: .system)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                elapsed += interval
            }

            if !Task.isCancelled {
                appendLine("✅ Resumed after \(String(format: "%.1f", safeSeconds))s", type: .system)
            }

            finishExecution()
        }
    }

    // MARK: - Async Shell Execution with Timeout and Streaming

    /// - Input: команда.
    /// - Output: нет.
    /// - What: запускает shell-команду в выбранном workspace и стримит вывод.
    /// - Dependencies: `appState.selectedWorkspace`, `currentTask`, `isExecuting`.
    private func startAsyncExecution(command cmd: String) {
        isExecuting = true
        executionStartTime = Date()

        guard let workspacePath = appState.selectedWorkspace?.path else {
            appendLine("Error: no workspace selected", type: .error)
            finishExecution()
            return
        }

        currentTask = Task {
            let shellProcess = Process()
            shellProcess.executableURL = URL(fileURLWithPath: "/bin/zsh")
            shellProcess.arguments = ["-c", cmd]
            shellProcess.currentDirectoryURL = URL(fileURLWithPath: workspacePath)

            let outputPipe = Pipe()
            let errorPipe = Pipe()
            shellProcess.standardOutput = outputPipe
            shellProcess.standardError = errorPipe

            // Make stdin available for interactive commands
            let stdinPipe = Pipe()
            shellProcess.standardInput = stdinPipe

            do {
                try shellProcess.run()

                // Stream stdout in real-time
                let outHandle = outputPipe.fileHandleForReading
                outHandle.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else { return }
                    if let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Task { @MainActor in
                            self.appendLine(text, type: .output)
                        }
                    }
                }

                // Stream stderr in real-time
                let errHandle = errorPipe.fileHandleForReading
                errHandle.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else { return }
                    if let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Task { @MainActor in
                            self.appendLine(text, type: .error)
                        }
                    }
                }

                // Wait with timeout
                let deadline = Date().addingTimeInterval(timeoutSeconds)
                var stoppedByUser = false

                while shellProcess.isRunning, Date() < deadline {
                    if Task.isCancelled {
                        stoppedByUser = true
                        break
                    }
                    try? await Task.sleep(nanoseconds: 50_000_000) // 50ms poll
                }

                // Stop or timeout: SIGTERM, then SIGKILL, waiting with async
                // sleeps. `waitUntilExit()` here blocked the main thread, and
                // a user "Stop" was reported as a timeout (audit 2026-12-11, F32).
                if shellProcess.isRunning {
                    let pid = shellProcess.processIdentifier
                    shellProcess.terminate()
                    // The task may be cancelled, and a cancelled `Task.sleep`
                    // returns at once: wait on a timer instead (up to 2 s).
                    for _ in 0..<40 where Darwin.kill(pid, 0) == 0 {
                        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { done.resume() }
                        }
                    }
                    if Darwin.kill(pid, 0) == 0 { _ = Darwin.kill(pid, SIGKILL) }
                    if !stoppedByUser {
                        appendLine("⚠️ Command timed out after \(Int(timeoutSeconds))s and was killed", type: .error)
                    }
                }

                // Clean up handlers
                outHandle.readabilityHandler = nil
                errHandle.readabilityHandler = nil

                // `terminationStatus` throws while the process still runs.
                if !stoppedByUser, !shellProcess.isRunning {
                    let exitCode = shellProcess.terminationStatus
                    if exitCode != 0, exitCode != 15 /* SIGTERM */ {
                        appendLine("exit code: \(exitCode)", type: .error)
                    }
                }

            } catch {
                appendLine("Error: \(error.localizedDescription)", type: .error)
            }

            finishExecution()
        }
    }

    // MARK: - Execution Control

    /// - Input: нет.
    /// - Output: нет.
    /// - What: отменяет задачу, пишет «Stopped» и завершает исполнение.
    /// - Dependencies: `currentTask`, `appendLine`, `finishExecution`.
    private func stopExecution() {
        currentTask?.cancel()
        currentTask = nil
        appendLine("⛔ Stopped", type: .system)
        finishExecution()
    }

    @MainActor
    /// - Input: нет.
    /// - Output: нет.
    /// - What: сбрасывает флаг исполнения, время и задачу.
    /// - Dependencies: `isExecuting`, `executionStartTime`, `currentTask`.
    private func finishExecution() {
        isExecuting = false
        executionStartTime = nil
        currentTask = nil
    }

    private let maxTerminalLines = 500

    @MainActor
    /// - Input: текст и тип строки.
    /// - Output: нет.
    /// - What: добавляет каждую непустую строку в вывод.
    /// - Dependencies: `output`, `LineType`.
    private func appendLine(_ text: String, type: LineType) {
        let lines = text.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            output.append(TerminalLine(text: trimmed, type: type))
        }
        // Prune oldest lines when exceeding max to prevent unbounded memory growth
        if output.count > maxTerminalLines {
            output.removeFirst(output.count - maxTerminalLines)
        }
    }
}

package struct TerminalLine: Identifiable {
    package let id = UUID()
    package let text: String
    package let type: LineType
    
    package var color: Color {
        switch type {
        case .command: return Color.mimo.cyan
        case .output: return Color.mimo.textPrimary
        case .error: return Color.mimo.error
        case .system: return Color.mimo.textMuted
        }
    }
}

package enum LineType {
    case command, output, error, system
}
