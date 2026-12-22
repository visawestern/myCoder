import SwiftUI

/// Скопировать строку в общий буфер — id чата из меню строки.
/// Раньше жил private в `SidebarChatRows.swift`; теперь меню общее для
/// проектного и безпроектного чата, поэтому хелпер тоже общий.
/// - Input: id чата и операция записи в выбранный буфер.
/// - Output: none.
/// - What: заменяет содержимое общего буфера строкой.
/// - Dependencies: `NSPasteboard`.
@MainActor
func copyChatIDToClipboard(_ string: String, pasteboard: NSPasteboard = .general,
                           write: (NSPasteboard, String) -> Void = replaceChatID) {
    write(pasteboard, string)
}

/// - Input: целевой буфер и id чата.
/// - Output: none.
/// - What: очищает старые форматы и записывает id без преобразований.
/// - Dependencies: NSPasteboard.
private func replaceChatID(_ pasteboard: NSPasteboard, _ string: String) {
    pasteboard.clearContents()
    pasteboard.setString(string, forType: .string)
}

/// Пункт полного меню строки чата. Чистая модель: состав меню покрыт
/// тестами без SwiftUI.
package enum ChatRowMenuItem: Equatable, Hashable {
    case rename
    case shareTranscript
    case copyID
    case exportTranscript
    case divider
    case showInFinder
    case newTask
    case archive
    case pin
    case delete
}

/// Состав меню: один список для обеих строк сайдбара. Owner report
/// 2026-12-14 — у чата без проекта правый клик показывал только
/// «Copy chat ID»/«Pin», без удаления и прочих действий.
package enum ChatRowMenuLogic {
    /// - Input: есть ли папка для Finder, доступен ли «New task» (workspace),
    ///   можно ли пинить чат.
    /// - Output: пункты в порядке отображения; `delete` всегда последний.
    /// - What: чистая сборка списка — без SwiftUI и AppState.
    /// - Dependencies: нет.
    package static func items(hasFinderTarget: Bool,
                      hasNewTask: Bool,
                      canPin: Bool) -> [ChatRowMenuItem] {
        var items: [ChatRowMenuItem] = [
            .rename, .shareTranscript, .copyID, .exportTranscript
        ]
        if hasFinderTarget || hasNewTask {
            items.append(.divider)
            if hasFinderTarget { items.append(.showInFinder) }
            if hasNewTask { items.append(.newTask) }
        }
        items.append(.archive)
        if canPin { items.append(.pin) }
        items.append(.divider)
        items.append(.delete)
        return items
    }
}

/// Действия строки для общего меню. Nil-замыкания скрывают неприменимые
/// пункты: у standalone-чата нет папки и workspace, у проектного чата нет
/// отдельного пина (он есть кнопкой при наведении).
package struct ChatRowMenuActions {
    package let sessionID: String
    package let title: String
    package let isPinned: Bool
    package let onShare: () -> Void
    package let onExport: () -> Void
    package let onShowInFinder: (() -> Void)?
    package let onNewTask: (() -> Void)?
    package let onArchive: () -> Void
    package let onDelete: () -> Void
    package let onTogglePin: (() -> Void)?

    package init(sessionID: String, title: String, isPinned: Bool, onShare: @escaping () -> Void, onExport: @escaping () -> Void, onShowInFinder: (() -> Void)? = nil, onNewTask: (() -> Void)? = nil, onArchive: @escaping () -> Void, onDelete: @escaping () -> Void, onTogglePin: (() -> Void)? = nil) {
        self.sessionID = sessionID
        self.title = title
        self.isPinned = isPinned
        self.onShare = onShare
        self.onExport = onExport
        self.onShowInFinder = onShowInFinder
        self.onNewTask = onNewTask
        self.onArchive = onArchive
        self.onDelete = onDelete
        self.onTogglePin = onTogglePin
    }
}

extension View {
    /// Полное контекстное меню строки чата (правый клик): rename, share,
    /// copy id, export, finder/new task (если применимо), archive, pin,
    /// delete с подтверждением.
    ///
    /// - Input: `actions` — данные строки и замыкания; `isRenaming` /
    ///   `renameText` — состояние инлайн-переименования строки.
    /// - Output: view с `.contextMenu` и `.alert` подтверждения удаления.
    /// - What: рендерит пункты из `ChatRowMenuLogic.items`.
    /// - Dependencies: `ChatRowMenuLogic`, `copyChatIDToClipboard`, L.t.
    package func chatRowContextMenu(_ actions: ChatRowMenuActions,
                            isRenaming: Binding<Bool>,
                            renameText: Binding<String>) -> some View {
        modifier(ChatRowContextMenuModifier(
            actions: actions, isRenaming: isRenaming, renameText: renameText
        ))
    }
}

private struct ChatRowContextMenuModifier: ViewModifier {
    package let actions: ChatRowMenuActions
    @Binding package var isRenaming: Bool
    @Binding package var renameText: String
    @State private var showingDeleteConfirm = false

    /// - Input: содержимое строки.
    /// - Output: строка с контекстным меню и подтверждением удаления.
    /// - What: пункты из `ChatRowMenuLogic.items`.
    /// - Dependencies: `ChatRowMenuLogic`, L.t.
    package func body(content: Content) -> some View {
        let items = ChatRowMenuLogic.items(
            hasFinderTarget: actions.onShowInFinder != nil,
            hasNewTask: actions.onNewTask != nil,
            canPin: actions.onTogglePin != nil
        )
        content
            .contextMenu {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    menuItem(item)
                }
            }
            .alert(L.t("Delete this chat?"), isPresented: $showingDeleteConfirm) {
                Button(L.t(AppLocalizationKey.locDelete), role: .destructive) {
                    actions.onDelete()
                }
                Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {}
            } message: {
                Text(L.t("This permanently removes the chat and its messages from the local database. It cannot be undone."))
            }
    }

    @ViewBuilder
    /// - Input: пункт меню.
    /// - Output: кнопка или разделитель.
    /// - What: подпись через L.t и действие из `actions`.
    /// - Dependencies: `ChatRowMenuActions`.
    private func menuItem(_ item: ChatRowMenuItem) -> some View {
        switch item {
        case .rename:
            Button(L.t("Rename…")) {
                renameText = actions.title
                isRenaming = true
            }
        case .shareTranscript:
            Button(L.t("Share transcript")) { actions.onShare() }
        case .copyID:
            Button(L.t("Copy chat ID")) { copyChatIDToClipboard(actions.sessionID) }
        case .exportTranscript:
            Button(L.t("Export transcript…")) { actions.onExport() }
        case .divider:
            Divider()
        case .showInFinder:
            if let action = actions.onShowInFinder {
                Button(L.t(AppLocalizationKey.locShowInFinder)) { action() }
            }
        case .newTask:
            if let action = actions.onNewTask {
                Button(L.t(AppLocalizationKey.locNewTaskSidebar)) { action() }
            }
        case .archive:
            Button(L.t(AppLocalizationKey.locArchive)) { actions.onArchive() }
        case .pin:
            if let action = actions.onTogglePin {
                Button(L.t(actions.isPinned ? "Unpin chat" : "Pin chat to top")) { action() }
            }
        case .delete:
            Button(L.t("Delete…"), role: .destructive) {
                showingDeleteConfirm = true
            }
        }
    }
}

/// Инлайн-переименование строки чата: поле + сохранить/отмена.
/// Общее для проектного и безпроектного чата.
package struct ChatRowRenameField: View {
    @Binding package var text: String
    package let leadingPadding: CGFloat
    package let isRenaming: Bool
    package let onCommit: () -> Void
    package let onCancel: () -> Void
    @FocusState private var focused: Bool

    package var body: some View {
        HStack(spacing: 6) {
            TextField(L.t("Chat title"), text: $text)
                .textFieldStyle(.plain)
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.textPrimary)
                .focused($focused)
                .onAppear { focused = true }
                .onSubmit(onCommit)
                .onChange(of: focused) { _, isFocused in
                    if !isFocused, isRenaming { onCommit() }
                }
                .onExitCommand { onCancel() }

            Button(action: onCommit) {
                Image(systemName: "checkmark")
                    .interfaceFont(size: 10, weight: .semibold)
                    .foregroundColor(Color.mimo.cyan)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t("Save title"))

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t("Cancel rename"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, leadingPadding)
        .padding(.trailing, 14)
        .padding(.vertical, 5)
    }
}
