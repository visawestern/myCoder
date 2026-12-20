import SwiftUI

/// Right-panel sub-agent list: at most five fixed-height rows, a scroll for
/// the rest, sibling listing while a child is open, and a parent breadcrumb.
/// Split from RightPanelView.swift to keep every file under 600 lines.
package struct SubagentsSection: View {
    @EnvironmentObject package var appState: AppState
    /// Свёрнутость секции и клик по её заголовку.
    package let spoiler: RightPanelSpoilerBinding

    private var language: AppLanguage { appState.appLanguage }
    private var total: Int { appState.subagentSessions.count }

    package var body: some View {
        Group {
        if total > 0 || appState.subagentParentSession != nil {
        VStack(alignment: .leading, spacing: 8) {
            RightPanelSpoilerHeader(
                section: .subagents,
                title: AppLocalization.string(.subagentsTitle, language: language),
                icon: RightPanelLayout.subagentsIcon,
                tint: Color.mimo.violet,
                isCollapsed: spoiler.isCollapsed(.subagents),
                count: total,
                onToggle: { spoiler.toggle(.subagents) }
            )

            RightPanelSpoilerBody(isCollapsed: spoiler.isCollapsed(.subagents)) {
                subagentBody
            }
        }
        .padding(RightPanelLayout.sectionInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        }
        }
    }

    /// Содержимое секции: хлебная крошка родителя, список субагентов или
    /// пустое состояние.
    ///
    /// Входы: `appState.subagentSessions` и `subagentParentSession`.
    /// Выходы: список строк фиксированной высоты (до пяти видимых).
    /// Зависимости: `SubagentListLogic` (высоты), `SubagentRow`.
    @ViewBuilder
    private var subagentBody: some View {
        // A child chat keeps the section alive: list its siblings and
        // offer one click back to the parent instead of an empty panel.
        if let parent = appState.subagentParentSession {
            parentButton(parent)
        }

        if total > 0 {
            // Fixed viewport: at most five rows are visible, the rest
            // scroll inside this height (user directive 2026-11-13).
            ScrollView(.vertical,
                       showsIndicators: SubagentListLogic.shouldScroll(total: total)) {
                LazyVStack(spacing: 2) {
                    ForEach(appState.subagentSessions) { session in
                        SubagentRow(
                            session: session,
                            isSelected: session.id == appState.selectedSession?.id,
                            isWorktreeWorker: isWorktreeWorker(session),
                            onCancel: expectedTaskCancel(for: session)
                        ) {
                            appState.selectSession(session)
                        }
                        .frame(height: SubagentListLogic.rowHeight)
                    }
                }
            }
            .frame(height: SubagentListLogic.listHeight(total: total))
            .clipped()
        }
    }

    /// True when the child runs in an isolated worktree (its directory is not
    /// the parent's).
    /// - Input: session
    /// - Output: Bool
    /// - What: directory differs from the parent's
    /// - Dependencies: subagentParentSession, selectedWorkspace
    private func isWorktreeWorker(_ session: ChatSession) -> Bool {
        let parentDirectory = appState.subagentParentSession?.directory
            ?? appState.selectedWorkspace?.path
            ?? ""
        guard !parentDirectory.isEmpty, !session.directory.isEmpty else { return false }
        return session.directory != parentDirectory
    }

    /// Cancel action when the child belongs to a non-terminal expected task.
    /// Cancelling stops the pipeline after its current phase (the worker's
    /// writes stay confined to its worktree, which is then removed).
    /// - Input: session
    /// - Output: cancel closure or nil
    /// - What: only for a non-terminal expected task
    /// - Dependencies: ExpectedTaskStore
    private func expectedTaskCancel(for session: ChatSession) -> (() -> Void)? {
        guard let task = appState.environment.expectedTasks
            .tasks(for: session.parentSessionID ?? "")
            .first(where: { $0.childSessionID == session.id }),
            !task.isTerminal else { return nil }
        return { appState.environment.expectedTaskDispatcher.cancel(taskID: task.id, sessionID: task.sessionID) }
    }

    /// Breadcrumb shown while the user reads a child chat.
    ///
    /// - Input: `parent` — the chat that spawned the visible sub-agent.
    /// - Output: кнопка возврата к родителю.
    /// - What: показывает заголовок родителя и переключает на него чат.
    /// - Dependencies: `appState.selectSession`.
    private func parentButton(_ parent: ChatSession) -> some View {
        Button {
            appState.selectSession(parent)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left")
                    .interfaceFont(size: 9, weight: .semibold)
                Text(parent.title)
                    .interfaceFont(size: 11)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .foregroundColor(Color.mimo.textSecondary)
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(Color.mimo.surfaceHover)
            .cornerRadius(6)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t(AppLocalizationKey.subagentBackToParent))
        .accessibilityLabel(L.t(AppLocalizationKey.subagentBackToParent))
    }
}

package struct SubagentRow: View {
    package let session: ChatSession
    /// Highlighted while its transcript is open in the chat panel.
    package var isSelected: Bool = false
    /// Shows the worktree marker for isolated workers.
    package var isWorktreeWorker: Bool = false
    /// Present when the row can stop its expected task.
    package var onCancel: (() -> Void)? = nil
    package let onOpen: () -> Void
    @State private var hovering = false

    private var statusColor: Color {
        switch session.subagentStatus {
        case SubagentRunner.statusRunning: return Color.mimo.warning
        case SubagentRunner.statusFailed: return Color.mimo.error
        default: return Color.mimo.success
        }
    }

    private var statusIcon: String {
        switch session.subagentStatus {
        case SubagentRunner.statusRunning: return RightPanelLayout.subagentRunningIcon
        case SubagentRunner.statusFailed: return RightPanelLayout.subagentFailedIcon
        default: return RightPanelLayout.subagentDoneIcon
        }
    }

    package var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 6) {
                Image(systemName: statusIcon)
                    .interfaceFont(size: 10, weight: .semibold)
                    .foregroundColor(statusColor)
                    .frame(width: 12, alignment: .center)
                Text(session.title)
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if isWorktreeWorker {
                    Image(systemName: "arrow.triangle.branch")
                        .interfaceFont(size: 9)
                        .foregroundColor(Color.mimo.textMuted)
                        .help(L.t(AppLocalizationKey.locWorkerWorktreesEnabled))
                }
                if let onCancel {
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .interfaceFont(size: 8)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .help(L.t(AppLocalizationKey.locCancel))
                }
                SubagentDurationLabel(session: session)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? Color.mimo.brand.opacity(0.14)
                    : (hovering ? Color.mimo.brand.opacity(0.08) : Color.clear)
            )
            .cornerRadius(6)
        }
        .buttonStyle(HandCursorButtonStyle())
        .onHover { hovering = $0 }
        .help(session.title)
    }
}


/// Длительность субагента: у работающего тикает каждую секунду, у готового
/// фиксируется по последнему событию (владелец 17.12: раньше строка
/// обновлялась только при добавлении нового субагента).
package struct SubagentDurationLabel: View {
    package let session: ChatSession

    /// - Input: нет.
    /// - Output: true, пока субагент работает.
    /// - What: по статусу сессии решает, тикать ли продолжительности.
    /// - Dependencies: `SubagentRunner.statusRunning`.
    private var isRunning: Bool { session.subagentStatus == SubagentRunner.statusRunning }

    package var body: some View {
        Group {
            if isRunning {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    label(now: context.date)
                }
            } else {
                label(now: session.updatedAt)
            }
        }
        .interfaceFont(size: 10)
        .foregroundColor(Color.mimo.textMuted)
    }

    /// - Input: текущий момент (тикает TimelineView).
    /// - Output: текст длительности.
    /// - What: отдаёт решение чистой логике `SubagentDurationLogic`.
    /// - Dependencies: `SubagentDurationLogic.label`.
    private func label(now: Date) -> some View {
        Text(SubagentDurationLogic.label(
            createdAt: session.createdAt,
            updatedAt: session.updatedAt,
            isRunning: isRunning,
            now: now))
    }
}
