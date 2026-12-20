import SwiftUI
import AppKit

/// Одна вкладка чата: логотип проекта (или буква), заголовок чата, крестик.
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
    @State private var hovering = false
    @State private var logo: NSImage?
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var showingDeleteConfirm = false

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

    package var body: some View {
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

            Button(action: { appState.closeChatTab(id: tab.id) }) {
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
        .onTapGesture { appState.selectChatTab(id: tab.id) }
        // Меню правой кнопки — как у вкладок браузера (owner directive
        // 2026-12-04): новый чат, переход, закрепление, переименование,
        // экспорт, копирование, закрытие (с учётом закреплённых) и удаление.
        // Состав массовых действий берётся из `contextMenuActions` по индексу
        // ИМЕННО этой вкладки; закреплённые массовыми командами не закрываются.
        .contextMenu {
            Button {
                appState.newChatFromTitlebar()
            } label: {
                Label(L.t("New chat"), systemImage: "plus")
            }

            Button {
                appState.selectChatTab(id: tab.id)
            } label: {
                Label(L.t(AppLocalizationKey.locGoToChat), systemImage: "arrow.right.circle")
            }
            .disabled(isSelected)

            Divider()

            Button {
                appState.toggleChatTabPin(id: tab.id)
            } label: {
                Label(tab.isPinned ? L.t("Unpin tab") : L.t("Pin tab"),
                      systemImage: tab.isPinned ? "pin.slash" : "pin")
            }

            Button {
                renameText = title
                isRenaming = true
            } label: {
                Label(L.t("Rename…"), systemImage: "pencil")
            }

            Button {
                Task { _ = await appState.exportSessionTranscript(sessionId: tab.id, fallbackTitle: title) }
            } label: {
                Label(L.t("Export transcript…"), systemImage: "square.and.arrow.up")
            }

            Menu {
                Button {
                    copyToPasteboard(title)
                } label: {
                    Label(L.t("Copy title"), systemImage: "textformat")
                }
                Button {
                    copyToPasteboard(tab.id)
                } label: {
                    Label(L.t("Copy chat ID"), systemImage: "number")
                }
                Button {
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
                appState.reopenClosedChatTab()
            } label: {
                Label(L.t("Reopen closed tab"), systemImage: "arrow.counterclockwise")
            }
            .disabled(!canReopenClosed)

            Divider()

            Button {
                appState.closeChatTab(id: tab.id)
            } label: {
                Label(L.t(AppLocalizationKey.locCloseTab), systemImage: "xmark")
            }
            .disabled(!actions.closeTab)

            Button {
                appState.closeOtherChatTabs(keepID: tab.id)
            } label: {
                Label(L.t(AppLocalizationKey.locCloseOtherChatTabs), systemImage: "square.on.square")
            }
            .disabled(!actions.closeOthers)

            Button {
                appState.closeChatTabsToTheLeft(id: tab.id)
            } label: {
                Label(L.t("Close tabs to the left"), systemImage: "arrow.left.to.line")
            }
            .disabled(!actions.closeToLeft)

            Button {
                appState.closeTabsToTheRight(id: tab.id)
            } label: {
                Label(L.t(AppLocalizationKey.locCloseTabsToRight), systemImage: "arrow.right.to.line")
            }
            .disabled(!actions.closeToRight)

            Button {
                appState.closeAllChatTabs()
            } label: {
                Label(L.t("Close all unpinned tabs"), systemImage: "xmark.square")
            }
            .disabled(!actions.closeAllUnpinned)

            Divider()

            Button(role: .destructive) {
                showingDeleteConfirm = true
            } label: {
                Label(L.t("Delete…"), systemImage: "trash")
            }
        }
        .alert(L.t("Rename chat"), isPresented: $isRenaming) {
            TextField(L.t("Chat title"), text: $renameText)
            Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {}
            Button(L.t("Save title")) {
                appState.renameSessionInDatabaseUI(id: tab.id, title: renameText)
            }
        }
        .alert(L.t("Delete this chat?"), isPresented: $showingDeleteConfirm) {
            Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {}
            Button(L.t("Delete…"), role: .destructive) {
                appState.deleteSessionInDatabaseUI(id: tab.id)
            }
        } message: {
            Text(L.t("This permanently removes the chat and its messages from the local database. It cannot be undone."))
        }
        .help(project.map { "\($0.name) · \(title)" } ?? title)
        .accessibilityIdentifier("titlebar-chat-tab")
        // Логотип проекта (favicon/logo, Xcode AppIcon, dist/build, .app) —
        // та же находка, что в сайдбаре; без него — цветная буква.
        .task(id: project?.path ?? "") {
            guard let path = project?.path else {
                logo = nil
                return
            }
            logo = await ProjectIconLoader.loadIcon(for: path)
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

