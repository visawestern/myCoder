import SwiftUI
import Foundation
import AppKit
import Combine

/// Правая панель «Терминал»: только активные фоновые команды открытого чата
/// (директива 2026-12-13; раньше показывались и завершённые). Команда модели
/// выполняется отдельно, видна здесь, можно раскрыть и посмотреть вывод,
/// остановить или скопировать. Список строго привязан к открытому чату и
/// показывает не больше 10 активных команд (директива 2026-11-13).
package struct TerminalSection: View {
    @EnvironmentObject package var appState: AppState
    @Environment(WorkspacePanelVisibilityPresentation.self) private var scenePanelVisibility: WorkspacePanelVisibilityPresentation?
    /// Свёрнутость секции и клик по её заголовку.
    package let spoiler: RightPanelSpoilerBinding
    private let notifications: NotificationCenter
    private let readSnapshot: (@Sendable (String) async -> [BackgroundCommandTask])?
    @State private var snapshot: TerminalActivitySnapshot?
    @State private var latestRead: TerminalActivityRead?
    @State private var isMounted = false
    @State private var expandedID: String?
    @State private var copiedCommandID: String?
    @State private var copiedOutputID: String?

    /// - Input: section disclosure state and the optional offline display fixture.
    /// - Output: a section using the owning app's command center by default.
    /// - What: the fixture supplies only rows and notifications; it cannot execute commands.
    /// - Dependencies: RightPanelSpoilerBinding, NotificationCenter.
    init(spoiler: RightPanelSpoilerBinding, notifications: NotificationCenter = .default,
         readSnapshot: (@Sendable (String) async -> [BackgroundCommandTask])? = nil) {
        self.spoiler = spoiler
        self.notifications = notifications
        self.readSnapshot = readSnapshot
    }

    private var panelLayout: any WorkspacePanelVisibilityBacking {
        WorkspacePanelVisibilityPresentation.resolved(scenePanelVisibility, fallback: appState.layout)
    }

    private var activityScope: TerminalActivityScope? {
        guard let session = appState.selectedSession, !session.id.isEmpty else { return nil }
        return TerminalActivityScope(
            owner: ObjectIdentifier(appState), sessionID: session.id, sessionDirectory: session.directory,
            selectionEpoch: appState.sessionRecords.selectionEpoch,
            workspaceVisit: appState.tabs.workspaceSelectionGeneration
        )
    }

    package var body: some View {
        let scope = activityScope
        let tasks = snapshot?.visibleTasks(in: scope) ?? []
        // Keep a real layout node mounted while there are no rows. An
        // empty conditional Group does not own a reliable appearance callback.
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            if !tasks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    RightPanelSpoilerHeader(
                        section: .terminal,
                        title: L.t(AppLocalizationKey.locTerminalTitle),
                        icon: "terminal",
                        tint: Color.mimo.violet,
                        isCollapsed: spoiler.isCollapsed(.terminal),
                        count: tasks.count,
                        onToggle: { spoiler.toggle(.terminal) }
                    ) {
                        Button(action: { panelLayout.showTerminal = true }) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .interfaceFont(size: 10)
                                .foregroundColor(Color.mimo.textMuted)
                        }
                        .buttonStyle(HandCursorButtonStyle())
                        .help(L.t(AppLocalizationKey.locTerminalOpen))
                    }

                    RightPanelSpoilerBody(isCollapsed: spoiler.isCollapsed(.terminal)) {
                        terminalBody(tasks)
                    }
                }
                .padding(RightPanelLayout.sectionInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(height: tasks.isEmpty ? 0 : nil)
        .onAppear {
            isMounted = true
            refresh()
        }
        .onDisappear {
            isMounted = false
            latestRead = nil
            snapshot = nil
        }
        // The command actor posts these off the main actor; the view owns its snapshot.
        .onReceive(notifications.publisher(for: .backgroundCommandChanged)
            .receive(on: DispatchQueue.main)) { _ in
                refresh()
            }
        .onChange(of: scope) { _, _ in
            // The body already hides rows owned by the previous visit, including
            // A → B → A before SwiftUI runs this refresh.
            expandedID = nil
            refresh()
        }
    }

    /// Содержимое секции: строки команд либо пустое состояние.
    ///
    /// - Input: the visible visit's rows and the current expanded row.
    /// - Output: the list of active command rows.
    /// - What: renders only the snapshot admitted and presented by this visit.
    /// - Dependencies: row(_:).
    @ViewBuilder
    private func terminalBody(_ tasks: [BackgroundCommandTask]) -> some View {
        ForEach(tasks) { task in
            row(task)
        }
    }

    /// One command row: status, title, quick actions and (when expanded)
    /// command/output/working directory. Input: the task to render. Output:
    /// the row view. Depends on the copy/stop/remove helpers below.
    /// - Input: `task` — BackgroundCommandTask
    /// - Output: some View
    /// - What: One command row: status, title, quick actions and (when expanded) command/output/working directory. Input: the task to render. Output: the row view. Depends on the copy/stop/remove helpers below.
    /// - Dependencies: `BackgroundCommandTask`, `View`, `VStack`, `HStack`, `Spacer`
    private func row(_ task: BackgroundCommandTask) -> some View {
        let isExpanded = expandedID == task.id
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                statusIcon(for: task)
                titleButton(for: task, isExpanded: isExpanded)
                Spacer(minLength: 0)
                if !task.isCompleted {
                    stopButton(for: task)
                }
                copyCommandButton(for: task)
                if task.isCompleted {
                    removeButton(for: task)
                    exitCodeLabel(for: task)
                }
            }
            if isExpanded {
                details(for: task)
            }
        }
        .padding(.vertical, 2)
    }

    /// Leading status indicator: spinner while running, result icon when done.
    /// Input: task. Output: icon view. No side effects.
    /// - Input: `task` — BackgroundCommandTask
    /// - Output: some View
    /// - What: Leading status indicator: spinner while running, result icon when done.
    /// - Dependencies: `BackgroundCommandTask`, `View`, `Group`, `Image`, `Color.mimo`, `ProgressView`
    private func statusIcon(for task: BackgroundCommandTask) -> some View {
        Group {
            if task.isCompleted {
                Image(systemName: task.state == .terminated ? "xmark.circle" : "checkmark.circle")
                    .interfaceFont(size: 10)
                    .foregroundColor(task.state == .terminated ? Color.mimo.error : Color.mimo.success)
            } else {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .scaleEffect(0.7)
                    .frame(width: 10, height: 10)
            }
        }
    }

    /// Tappable command title that expands/collapses the output. Input: task
    /// and its current expansion flag. Output: button view. Depends on
    /// `expandedID`.
    /// - Input: `task` — BackgroundCommandTask, `isExpanded` — Bool
    /// - Output: some View
    /// - What: Tappable command title that expands/collapses the output. Input: task and its current expansion flag. Output: button view. Depends on `expandedID`.
    /// - Dependencies: `BackgroundCommandTask`, `View`, `Button`, `Text`, `Color.mimo`, `HandCursorButtonStyle`
    private func titleButton(for task: BackgroundCommandTask, isExpanded: Bool) -> some View {
        Button(action: { withAnimation { expandedID = isExpanded ? nil : task.id } }) {
            Text(task.displayTitle)
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(Color.mimo.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .buttonStyle(HandCursorButtonStyle())
    }

    /// Stop a running command. Input: task. Output: button view. Depends on
    /// `BackgroundCommandCenter.cancel`, which terminates the process; the
    /// awaiting agent turn then receives the terminated result.
    /// - Input: `task` — BackgroundCommandTask
    /// - Output: some View
    /// - What: Stop a running command. Input: task. Output: button view. Depends on `BackgroundCommandCenter.cancel`, which terminates the process; the awaiting agent turn then receives the terminated result.
    /// - Dependencies: `BackgroundCommandTask`, `View`, `Button`, `Image`, `Color.mimo`, `HandCursorButtonStyle`
    private func stopButton(for task: BackgroundCommandTask) -> some View {
        Button(action: { stop(task) }) {
            Image(systemName: "stop.circle")
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.textMuted)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t(AppLocalizationKey.locTerminalCancel))
    }

    /// Copy the exact command line to the pasteboard. Input: task. Output:
    /// button view; shows a checkmark briefly after a successful copy.
    /// Depends on `copyToPasteboard` and `copiedCommandID`.
    /// - Input: `task` — BackgroundCommandTask
    /// - Output: some View
    /// - What: Copy the exact command line to the pasteboard. Input: task. Output: button view; shows a checkmark briefly after a successful copy. Depends on `copyToPasteboard` and `copiedCommandID`.
    /// - Dependencies: `BackgroundCommandTask`, `View`, `Button`, `Image`, `Color.mimo`, `HandCursorButtonStyle`
    private func copyCommandButton(for task: BackgroundCommandTask) -> some View {
        Button(action: {
            guard copyToPasteboard(task.command) else { return }
            markCopied(task.id, isOutput: false)
        }) {
            Image(systemName: copiedCommandID == task.id ? "checkmark" : "doc.on.doc")
                .interfaceFont(size: 10)
                .foregroundColor(copiedCommandID == task.id ? Color.mimo.success : Color.mimo.textMuted)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t(AppLocalizationKey.locTerminalCopyCommand))
    }

    /// Remove a completed row from the panel. Running tasks are not offered
    /// this action because their agent turn still awaits the result. Input:
    /// task. Output: button view. Depends on `BackgroundCommandCenter.remove`.
    /// - Input: `task` — BackgroundCommandTask
    /// - Output: some View
    /// - What: Remove a completed row from the panel. Running tasks are not offered this action because their agent turn still awaits the result. Input: task. Output: button view. Depends on `BackgroundCommandCenter.remove`.
    /// - Dependencies: `BackgroundCommandTask`, `View`, `Button`, `Image`, `Color.mimo`, `HandCursorButtonStyle`
    private func removeButton(for task: BackgroundCommandTask) -> some View {
        Button(action: { remove(task) }) {
            Image(systemName: "trash")
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.textMuted)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t(AppLocalizationKey.locTerminalRemove))
    }

    /// Exit-code badge of a finished command. Input: task. Output: text view.
    /// No side effects.
    /// - Input: `task` — BackgroundCommandTask
    /// - Output: some View
    /// - What: Exit-code badge of a finished command. Input: task. Output: text view. No side effects.
    /// - Dependencies: `BackgroundCommandTask`, `View`, `Text`, `Color.mimo`
    private func exitCodeLabel(for task: BackgroundCommandTask) -> some View {
        Text(task.exitCode == 0 ? "0" : "\(task.exitCode ?? -1)")
            .interfaceFont(size: 10, design: .monospaced)
            .foregroundColor(task.exitCode == 0 ? Color.mimo.success : Color.mimo.error)
    }

    /// Expanded body: command, captured output with a copy button, and the
    /// working directory. Input: task. Output: detail view. Depends on
    /// `copyToPasteboard` and `copiedOutputID`.
    /// - Input: `task` — BackgroundCommandTask
    /// - Output: some View
    /// - What: Expanded body: command, captured output with a copy button, and the working directory. Input: task. Output: detail view. Depends on `copyToPasteboard` and `copiedOutputID`.
    /// - Dependencies: `BackgroundCommandTask`, `View`, `VStack`, `Text`, `Color.mimo`, `HStack`
    private func details(for task: BackgroundCommandTask) -> some View {
        let output = task.displayOutput
        return VStack(alignment: .leading, spacing: 4) {
            Text(task.displayCommand)
                .interfaceFont(size: 10, design: .monospaced)
                .foregroundColor(Color.mimo.textSecondary)
                .lineLimit(2)
            HStack(alignment: .top, spacing: 4) {
                Text(output.isEmpty ? L.t("(no output)") : output)
                    .interfaceFont(size: 10, design: .monospaced)
                    .foregroundColor(Color.mimo.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(12)
                Button(action: {
                    guard copyToPasteboard(output) else { return }
                    markCopied(task.id, isOutput: true)
                }) {
                    Image(systemName: copiedOutputID == task.id ? "checkmark" : "doc.on.doc")
                        .interfaceFont(size: 9)
                        .foregroundColor(copiedOutputID == task.id ? Color.mimo.success : Color.mimo.textMuted)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t(AppLocalizationKey.locTerminalCopyOutput))
            }
            Text(task.workingDirectory)
                .interfaceFont(size: 9, design: .monospaced)
                .foregroundColor(Color.mimo.textMuted)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.mimo.backgroundAlt)
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    /// - Input: the currently mounted section and its selected chat visit.
    /// - Output: the latest active command list for that visit, if still current.
    /// - What: keeps the existing notification-driven read; never displays a
    ///   former visit or lets an older read replace a newer snapshot.
    /// - Dependencies: AppEnvironment.toolServices.backgroundCommands.
    private func refresh() {
        guard isMounted, let scope = activityScope else { return }
        let request = TerminalActivityRead(scope: scope)
        latestRead = request
        let commands = appState.environment.toolServices.backgroundCommands
        Task {
            let visible: [BackgroundCommandTask]
            if let readSnapshot {
                visible = await readSnapshot(scope.sessionID)
            } else {
                visible = await commands.activeSnapshot(sessionID: scope.sessionID)
            }
            guard let received = request.delivered(visible, latest: latestRead, liveScope: activityScope),
                  snapshot != received else { return }
            snapshot = received
        }
    }

    /// Stop a running task. Input: task. Output: none. Depends on
    /// `BackgroundCommandCenter.cancel`; the changed notification refreshes
    /// the list when the process actually exits.
    /// - Input: `task` — BackgroundCommandTask
    /// - Output: нет
    /// - What: Stop a running task. Input: task. Output: none. Depends on `BackgroundCommandCenter.cancel`; the changed notification refreshes the list when the process actually exits.
    /// - Dependencies: `BackgroundCommandTask`, `AppEnvironment.toolServices.backgroundCommands`
    private func stop(_ task: BackgroundCommandTask) {
        let commands = appState.environment.toolServices.backgroundCommands
        Task { await commands.cancel(id: task.id) }
    }

    /// Remove a completed task. Input: task. Output: none. Depends on
    /// `BackgroundCommandCenter.remove`; the notification triggers `refresh`.
    /// - Input: `task` — BackgroundCommandTask
    /// - Output: нет
    /// - What: Remove a completed task. Input: task. Output: none. Depends on `BackgroundCommandCenter.remove`; the notification triggers `refresh`.
    /// - Dependencies: `BackgroundCommandTask`, `AppEnvironment.toolServices.backgroundCommands`
    private func remove(_ task: BackgroundCommandTask) {
        let commands = appState.environment.toolServices.backgroundCommands
        Task { _ = await commands.remove(id: task.id) }
    }

    /// Put text on the system pasteboard. Input: arbitrary text. Output:
    /// `true` when the pasteboard accepted it. No app dependencies, so this
    /// helper can move to any macOS target unchanged.
    /// - Input: `text` — String
    /// - Output: Bool
    /// - What: Put text on the system pasteboard. Input: arbitrary text. Output: `true` when the pasteboard accepted it. No app dependencies, so this helper can move to any macOS target unchanged.
    /// - Dependencies: `NSPasteboard.general`
    private func copyToPasteboard(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Briefly show the "copied" checkmark on one of the row's copy buttons.
    /// Input: task id and whether the output (vs command) was copied. Output:
    /// none. Depends on `DispatchQueue.main`; the reset is UI-only.
    /// - Input: `id` — String, `isOutput` — Bool
    /// - Output: нет
    /// - What: Briefly show the "copied" checkmark on one of the row's copy buttons. none. Depends on `DispatchQueue.main`; the reset is UI-only.
    /// - Dependencies: `DispatchQueue.main`
    private func markCopied(_ id: String, isOutput: Bool) {
        if isOutput {
            copiedOutputID = id
        } else {
            copiedCommandID = id
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if isOutput, copiedOutputID == id {
                copiedOutputID = nil
            } else if !isOutput, copiedCommandID == id {
                copiedCommandID = nil
            }
        }
    }
}
