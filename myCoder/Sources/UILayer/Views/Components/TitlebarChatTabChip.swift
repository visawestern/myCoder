import SwiftUI
import AppKit

/// Одна вкладка чата: логотип проекта (или буква), заголовок чата, крестик.
@MainActor
package struct TitlebarChatTabChip: View {
    /// Вкладка целиком: id, заголовок, папка проекта, признак закреплённости.
    package let tab: ChatTab
    /// Состав массовых действий (считается наверху по всем вкладкам).
    package let actions: TitlebarTabsLogic.TabContextMenuActions
    /// Есть ли что возвращать пункту «Вернуть закрытую вкладку».
    package let canReopenClosed: Bool
    package let title: String
    package let project: Workspace?
    /// Визард проекта не окончен — на вкладке пометка.
    package var wizardUnfinished = false
    package let isSelected: Bool
    package let color: Color
    package let width: CGFloat
    @EnvironmentObject package var appState: AppState
    private var sceneAccess = WorkspaceTitlebarSceneAccess()
    @State private var hovering = false
    @State private var logo: NSImage?
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var showingDeleteConfirm = false
    @State private var renameReceipt: WorkspaceTitlebarAdmission.Receipt?
    @State private var deleteReceipt: WorkspaceTitlebarAdmission.Receipt?

    /// - Input: existing displayed tab, menu capabilities, title, project and appearance.
    /// - Output: the same visual tab chip with local presentation state.
    /// - What: captures no operational destination or scene authority during construction.
    /// - Dependencies: existing titlebar tab inputs.
    package init(tab: ChatTab, actions: TitlebarTabsLogic.TabContextMenuActions,
                 canReopenClosed: Bool, title: String, project: Workspace?,
                 wizardUnfinished: Bool = false, isSelected: Bool, color: Color, width: CGFloat) {
        self.tab = tab
        self.actions = actions
        self.canReopenClosed = canReopenClosed
        self.title = title
        self.project = project
        self.wizardUnfinished = wizardUnfinished
        self.isSelected = isSelected
        self.color = color
        self.width = width
    }

    private var isStandalone: Bool { tab.directory == ChatSession.standaloneProjectKey }

    /// Копирует строку в буфер обмена (меню «Копировать»).
    /// - Input: `string` — String
    /// - Output: нет
    /// - What: Копирует строку в буфер обмена (меню «Копировать»).
    /// - Dependencies: `NSPasteboard.general`
    private func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    @ViewBuilder
    package var body: some View {
        if sceneAccess.canPresent { admittedChip }
    }

    @ViewBuilder
    private var admittedChip: some View {
        let receipt = sceneAccess.capture(target: tab)
        HStack(spacing: 8) {
            avatar.frame(width: 18, height: 18)

            Text(title)
                .interfaceFont(size: 13, weight: isSelected ? .semibold : .regular)
                .foregroundColor(isSelected ? Color.mimo.textPrimary : Color.mimo.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            if tab.isPinned {
                // Закреплённая вкладка: пометка-булавка перед крестиком.
                Image(systemName: "pin.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Color.mimo.textMuted)
                    .help(L.t("Pinned"))
                    .accessibilityLabel(L.t("Pinned"))
            }

            if wizardUnfinished {
                // Пометка: визард проекта ещё не окончен.
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color.mimo.warning)
                    .help(L.t("Wizard not finished"))
                    .accessibilityLabel(L.t("Wizard not finished"))
            }

            Button(action: {
                guard sceneAccess.isCurrent(receipt) else { return }
                appState.closeChatTab(id: tab.id)
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Color.mimo.textSecondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .opacity(hovering || isSelected ? 1 : 0)
            .help(L.t(AppLocalizationKey.locClose))
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: TitlebarTabsLogic.tabHeight)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.mimo.surfaceHover
                      : (hovering ? Color.mimo.surface.opacity(0.6) : Color.clear))
        )
        // Текущая вкладка читается не только фоном: у соседних вкладок один
        // фон сливается, поэтому выделенная получает рамку цветом бренда
        // (owner directive 2026-12-03: «выделяй более чётко текущую вкладку»).
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.mimo.brand,
                              lineWidth: TitlebarTabsLogic.selectionBorderWidth)
                .opacity(isSelected ? 1 : 0)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            guard sceneAccess.isCurrent(receipt) else { return }
            appState.selectChatTab(id: tab.id)
        }
        // Меню правой кнопки — как у вкладок браузера (owner directive
        // 2026-12-04): новый чат, переход, закрепление, переименование,
        // экспорт, копирование, закрытие (с учётом закреплённых) и удаление.
        // Состав массовых действий берётся из `contextMenuActions` по индексу
        // ИМЕННО этой вкладки; закреплённые массовыми командами не закрываются.
        .contextMenu {
            Button {
                guard sceneAccess.isCurrent(receipt) else { return }
                appState.newChatFromTitlebar()
            } label: {
                Label(L.t("New chat"), systemImage: "plus")
            }

            Button {
                guard sceneAccess.isCurrent(receipt) else { return }
                appState.selectChatTab(id: tab.id)
            } label: {
                Label(L.t(AppLocalizationKey.locGoToChat), systemImage: "arrow.right.circle")
            }
            .disabled(isSelected)

            Divider()

            Button {
                guard sceneAccess.isCurrent(receipt) else { return }
                appState.toggleChatTabPin(id: tab.id)
            } label: {
                Label(tab.isPinned ? L.t("Unpin tab") : L.t("Pin tab"),
                      systemImage: tab.isPinned ? "pin.slash" : "pin")
            }

            Button {
                guard sceneAccess.isCurrent(receipt), let offered = sceneAccess.capture(target: tab) else { return }
                renameReceipt = offered
                renameText = title
                isRenaming = true
            } label: {
                Label(L.t("Rename…"), systemImage: "pencil")
            }

            Button {
                Task { @MainActor in
                    guard sceneAccess.isCurrent(receipt) else { return }
                    _ = await appState.exportSessionTranscript(sessionId: tab.id, fallbackTitle: title)
                }
            } label: {
                Label(L.t("Export transcript…"), systemImage: "square.and.arrow.up")
            }

            Menu {
                Button {
                    guard sceneAccess.isCurrent(receipt) else { return }
                    copyToPasteboard(title)
                } label: {
                    Label(L.t("Copy title"), systemImage: "textformat")
                }
                Button {
                    guard sceneAccess.isCurrent(receipt) else { return }
                    copyToPasteboard(tab.id)
                } label: {
                    Label(L.t("Copy chat ID"), systemImage: "number")
                }
                Button {
                    guard sceneAccess.isCurrent(receipt) else { return }
                    copyToPasteboard(tab.directory)
                } label: {
                    Label(L.t("Copy project path"), systemImage: "folder")
                }
                .disabled(isStandalone)
            } label: {
                Label(L.t(AppLocalizationKey.locCopy), systemImage: "doc.on.doc")
            }

            Divider()

            Button {
                guard sceneAccess.isCurrent(receipt) else { return }
                appState.reopenClosedChatTab()
            } label: {
                Label(L.t("Reopen closed tab"), systemImage: "arrow.counterclockwise")
            }
            .disabled(!canReopenClosed)

            Divider()

            Button {
                guard sceneAccess.isCurrent(receipt) else { return }
                appState.closeChatTab(id: tab.id)
            } label: {
                Label(L.t(AppLocalizationKey.locCloseTab), systemImage: "xmark")
            }
            .disabled(!actions.closeTab)

            Button {
                guard sceneAccess.isCurrent(receipt) else { return }
                appState.closeOtherChatTabs(keepID: tab.id)
            } label: {
                Label(L.t(AppLocalizationKey.locCloseOtherChatTabs), systemImage: "square.on.square")
            }
            .disabled(!actions.closeOthers)

            Button {
                guard sceneAccess.isCurrent(receipt) else { return }
                appState.closeChatTabsToTheLeft(id: tab.id)
            } label: {
                Label(L.t("Close tabs to the left"), systemImage: "arrow.left.to.line")
            }
            .disabled(!actions.closeToLeft)

            Button {
                guard sceneAccess.isCurrent(receipt) else { return }
                appState.closeTabsToTheRight(id: tab.id)
            } label: {
                Label(L.t(AppLocalizationKey.locCloseTabsToRight), systemImage: "arrow.right.to.line")
            }
            .disabled(!actions.closeToRight)

            Button {
                guard sceneAccess.isCurrent(receipt) else { return }
                appState.closeAllChatTabs()
            } label: {
                Label(L.t("Close all unpinned tabs"), systemImage: "xmark.square")
            }
            .disabled(!actions.closeAllUnpinned)

            Divider()

            Button(role: .destructive) {
                guard sceneAccess.isCurrent(receipt), let offered = sceneAccess.capture(target: tab) else { return }
                deleteReceipt = offered
                showingDeleteConfirm = true
            } label: {
                Label(L.t("Delete…"), systemImage: "trash")
            }
        }
        .alert(L.t("Rename chat"), isPresented: $isRenaming) {
            let offered = renameReceipt
            TextField(L.t("Chat title"), text: $renameText)
            Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {
                if renameReceipt == offered { renameReceipt = nil }
            }
            Button(L.t("Save title")) {
                guard renameReceipt == offered, sceneAccess.isCurrent(offered) else { return }
                renameReceipt = nil
                appState.renameSessionInDatabaseUI(id: tab.id, title: renameText)
            }
        }
        .alert(L.t("Delete this chat?"), isPresented: $showingDeleteConfirm) {
            let offered = deleteReceipt
            Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {
                if deleteReceipt == offered { deleteReceipt = nil }
            }
            Button(L.t("Delete…"), role: .destructive) {
                guard deleteReceipt == offered, sceneAccess.isCurrent(offered) else { return }
                deleteReceipt = nil
                appState.deleteSessionInDatabaseUI(id: tab.id)
            }
        } message: {
            Text(L.t("This permanently removes the chat and its messages from the local database. It cannot be undone."))
        }
        .disabled(receipt == nil)
        .help(project.map { "\($0.name) · \(title)" } ?? title)
        .accessibilityIdentifier("titlebar-chat-tab")
        // Логотип проекта (favicon/logo, Xcode AppIcon, dist/build, .app) —
        // та же находка, что в сайдбаре; без него — цветная буква.
        .task(id: project?.path ?? "") {
            guard sceneAccess.isCurrent(receipt), let path = project?.path else {
                logo = nil
                return
            }
            let loaded = await ProjectIconLoader.loadIcon(for: path)
            guard sceneAccess.isCurrent(receipt) else { return }
            logo = loaded
        }
    }

    @ViewBuilder private var avatar: some View {
        if let logo {
            Image(nsImage: logo)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 5))
        } else if let project {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(color)
                Text(TitlebarTabsLogic.initial(of: project.name))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(Color.mimo.textMuted)
                Image(systemName: "bubble.left")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.white)
            }
        }
    }
}

