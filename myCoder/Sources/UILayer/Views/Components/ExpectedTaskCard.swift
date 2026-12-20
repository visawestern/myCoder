import SwiftUI

/// One directive sent while a turn was running: its status, why it was
/// deferred or dispatched, the files involved, and the actions the user may
/// take. Rendered above the composer next to the pending-message cards.
package struct ExpectedTaskCard: View {
    package let task: ExpectedTask
    package var onOpenChild: ((String) -> Void)? = nil
    package var onCancel: (() -> Void)? = nil
    /// Принудительная отправка отложенной директивы в основной поток
    /// в обход решения оркестратора (owner 14.12).
    package var onForceSend: (() -> Void)? = nil
    /// Развёрнута ли карточка: полный комментарий вместо двух строк
    /// (владелец 17.12: длинный текст директивы не прочитать).
    @State private var isExpanded = false

    package init(task: ExpectedTask,
                 onOpenChild: ((String) -> Void)? = nil,
                 onCancel: (() -> Void)? = nil,
                 onForceSend: (() -> Void)? = nil) {
        self.task = task
        self.onOpenChild = onOpenChild
        self.onCancel = onCancel
        self.onForceSend = onForceSend
    }

    private var tone: Color {
        switch ExpectedTaskPresentationLogic.tone(for: task.status) {
        case "warning": return Color.mimo.warning
        case "brand": return Color.mimo.brand
        case "success": return Color.mimo.success
        case "error": return Color.mimo.error
        default: return Color.mimo.textMuted
        }
    }

    package var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: ExpectedTaskPresentationLogic.icon(for: task.status))
                .interfaceFont(size: 11, weight: .semibold)
                .foregroundColor(tone)
                .frame(width: 14, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(ExpectedTaskPresentationLogic.title(for: task))
                        .interfaceFont(size: 11, weight: .medium)
                        .foregroundColor(Color.mimo.textPrimary)
                        .lineLimit(isExpanded ? nil : 1)
                        .fixedSize(horizontal: false, vertical: isExpanded)
                    Text(L.t(ExpectedTaskPresentationLogic.labelKey(for: task.status)))
                        .interfaceFont(size: 9, weight: .medium)
                        .foregroundColor(tone)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(tone.opacity(0.12))
                        .cornerRadius(4)
                    Button {
                        isExpanded.toggle()
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .interfaceFont(size: 9, weight: .semibold)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .help(isExpanded ? L.t("Collapse") : L.t("Expand"))
                    .accessibilityIdentifier("expectedTaskExpand")
                    Spacer(minLength: 0)
                }
                if let reason = ExpectedTaskPresentationLogic.reasonText(for: task) {
                    if isExpanded {
                        // Полный комментарий директивы: прокрутка вместо
                        // раздувания карточки на весь экран.
                        ScrollView {
                            Text(reason)
                                .interfaceFont(size: 10)
                                .foregroundColor(Color.mimo.textMuted)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 220)
                    } else {
                        Text(reason)
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.textMuted)
                            .lineLimit(2)
                    }
                }
                if let files = ExpectedTaskPresentationLogic.filesText(for: task) {
                    Text(files)
                        .interfaceFont(size: 9)
                        .foregroundColor(Color.mimo.textMuted)
                        .lineLimit(isExpanded ? nil : 1)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: isExpanded)
                }
            }

            if let childID = task.childSessionID, let onOpenChild {
                Button { onOpenChild(childID) } label: {
                    Image(systemName: "arrow.up.right.square")
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t(AppLocalizationKey.subagentsTitle))
            }

            if let onForceSend,
               task.status == .deferred || task.status == .interrupted {
                Button { onForceSend() } label: {
                    Image(systemName: "paperplane.fill")
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.brand)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t("Send now"))
                .accessibilityIdentifier("expectedTaskForceSend")
            }

            if let onCancel, ExpectedTaskPresentationLogic.isActionable(task) {
                Button { onCancel() } label: {
                    Image(systemName: "xmark")
                        .interfaceFont(size: 9)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t(AppLocalizationKey.locCancel))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.mimo.surfaceHover.opacity(0.6))
        .cornerRadius(6)
    }
}

/// The list of actionable expected tasks of the open chat, shared by the
/// bottom bar and the centered card.
package struct ExpectedTasksSection: View {
    @ObservedObject package var store: ExpectedTaskStore
    package var onForceSend: ((ExpectedTask) -> Void)? = nil
    @EnvironmentObject package var appState: AppState

    package var body: some View {
        let tasks = store.tasks(for: appState.selectedSession?.id ?? "")
            .filter(ExpectedTaskPresentationLogic.isActionable)
        VStack(spacing: 4) {
            ForEach(tasks) { task in
                ExpectedTaskCard(
                    task: task,
                    onOpenChild: { childID in openSubagentChat(childID) },
                    onCancel: { appState.environment.expectedTaskDispatcher.cancel(taskID: task.id, sessionID: task.sessionID) },
                    onForceSend: onForceSend.map { handler in { handler(task) } }
                )
            }
        }
    }

    /// Opens the child chat linked to an expected task (it is listed in the
    /// right panel while running).
    /// - Input: child id
    /// - Output: none
    /// - What: opens the child transcript when known
    /// - Dependencies: appState.subagentSessions, sessions
    private func openSubagentChat(_ childID: String) {
        if let child = appState.subagentSessions.first(where: { $0.id == childID })
            ?? appState.sessions.first(where: { $0.id == childID }) {
            appState.selectSession(child)
        }
    }
}
