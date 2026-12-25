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

/// Действия строки для общего меню. Nil-замыкания скрывают неприменимые
/// пункты: у standalone-чата нет папки и workspace, у проектного чата нет
/// отдельного пина (он есть кнопкой при наведении).
package struct ChatRowMenuActions {
    package let copyID: ChatRowMenuCopyAction
    package let title: String
    package let isPinned: Bool
    package let onShare: () -> Void
    package let onExport: () -> Void
    package let onShowInFinder: (() -> Void)?
    package let onNewTask: (() -> Void)?
    package let onArchive: () -> Void
    package let onDelete: () -> Void
    package let onTogglePin: (() -> Void)?
    package let visible: Bool
    package let admit: () -> Bool
    package let onBeginRename: () -> Void

    package init(copyID: ChatRowMenuCopyAction, title: String, isPinned: Bool, onShare: @escaping () -> Void, onExport: @escaping () -> Void, onShowInFinder: (() -> Void)? = nil, onNewTask: (() -> Void)? = nil, onArchive: @escaping () -> Void, onDelete: @escaping () -> Void, onTogglePin: (() -> Void)? = nil,
                 visible: Bool = true, admit: @escaping () -> Bool = { true },
                 onBeginRename: @escaping () -> Void = {}) {
        self.copyID = copyID
        self.title = title
        self.isPinned = isPinned
        self.onShare = onShare
        self.onExport = onExport
        self.onShowInFinder = onShowInFinder
        self.onNewTask = onNewTask
        self.onArchive = onArchive
        self.onDelete = onDelete
        self.onTogglePin = onTogglePin
        self.visible = visible
        self.admit = admit
        self.onBeginRename = onBeginRename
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
    @State private var pendingDelete: (() -> Void)?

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
                if actions.visible {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        menuItem(item)
                    }
                }
            }
            .alert(L.t("Delete this chat?"), isPresented: $showingDeleteConfirm) {
                Button(L.t(AppLocalizationKey.locDelete), role: .destructive) {
                    let delete = pendingDelete
                    pendingDelete = nil
                    delete?()
                }
                Button(L.t(AppLocalizationKey.locCancel), role: .cancel) { pendingDelete = nil }
            } message: {
                Text(L.t("This permanently removes the chat and its messages from the local database. It cannot be undone."))
            }
    }

    @ViewBuilder
    /// - Input: пункт меню.
    /// - Output: кнопка или разделитель.
    /// - What: подпись из модели пункта и действие из `actions`.
    /// - Dependencies: `ChatRowMenuItem.buttonTitle`, `ChatRowMenuActions`.
    private func menuItem(_ item: ChatRowMenuItem) -> some View {
        let title = item.buttonTitle(isPinned: actions.isPinned)
        switch item {
        case .rename:
            Button(title) {
                guard actions.admit() else { return }
                actions.onBeginRename()
                renameText = actions.title
                isRenaming = true
            }
        case .shareTranscript:
            Button(title) { if actions.admit() { actions.onShare() } }
        case .copyID:
            Button(title) {
                guard actions.admit() else { return }
                actions.copyID.perform { copyChatIDToClipboard($0) }
            }
        case .exportTranscript:
            Button(title) { if actions.admit() { actions.onExport() } }
        case .divider:
            Divider()
        case .showInFinder:
            if let action = actions.onShowInFinder {
                Button(title) { if actions.admit() { action() } }
            }
        case .newTask:
            if let action = actions.onNewTask {
                Button(title) { if actions.admit() { action() } }
            }
        case .archive:
            Button(title) { if actions.admit() { actions.onArchive() } }
        case .pin:
            if let action = actions.onTogglePin {
                Button(title) { if actions.admit() { action() } }
            }
        case .delete:
            Button(title, role: .destructive) {
                guard actions.admit() else { return }
                let admit = actions.admit
                let delete = actions.onDelete
                pendingDelete = { if admit() { delete() } }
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
