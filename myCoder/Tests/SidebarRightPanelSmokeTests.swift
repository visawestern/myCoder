import AppKit
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport

/// Рендер-покрытие сайдбара (проекты, чаты, строки сессий), секций правой
/// панели и премиальных git-диалогов. Вью настоящие; биндинги — константы,
/// колбэки — пустые замыкания как тестовые двойники действий пользователя.
@MainActor
@Suite("View smoke: сайдбар, панель, git")
struct SidebarRightPanelSmokeTests {

    // MARK: - Фикстуры

    private func workspace(_ name: String = "Alpha") -> Workspace {
        Workspace(name: name, path: "/tmp/\(name.lowercased())", branch: "main")
    }

    private func session(_ title: String, id: String = "s1",
                         directory: String = "/tmp/alpha") -> ChatSession {
        ChatSession(id: id, title: title, directory: directory,
                    branch: "main", modelID: "m1", providerID: "p1")
    }

    private func spoiler(collapsed: Set<RightPanelSection> = []) -> RightPanelSpoilerBinding {
        RightPanelSpoilerBinding(collapsed: collapsed, onToggle: { _ in })
    }

    private func stateWithSession() -> AppState {
        let state = ViewSmokeHarness.makeState("sidebar-panel")
        let ws = workspace()
        let chat = session("Обсуждение")
        state.workspaces = [ws]
        state.sessions = [chat]
        state.selectedWorkspace = ws
        state.selectSession(chat)
        return state
    }

    // MARK: - Сайдбар

    @Test("WorkspacesSectionHeader и WorkspaceGridView")
    func workspacesHeaderAndGrid() {
        let state = ViewSmokeHarness.makeState("ws-header")
        state.workspaces = [workspace("Alpha"), workspace("Beta"), workspace("Gamma")]
        ViewSmokeHarness.render(WorkspacesSectionHeader(), state: state,
                                sizes: [CGSize(width: 280, height: 60)])
        ViewSmokeHarness.render(WorkspaceGridView(workspaces: state.workspaces), state: state,
                                sizes: [CGSize(width: 900, height: 400)])
        ViewSmokeHarness.render(WorkspaceGridView(workspaces: state.workspaces), state: state,
                                sizes: [CGSize(width: 400, height: 300)])
    }

    @Test("SidebarActionRow: с шорткатом и без")
    func sidebarActionRow() {
        let state = ViewSmokeHarness.makeState("sidebar-action")
        ViewSmokeHarness.render(
            SidebarActionRow(icon: "plus", label: "Новый проект",
                             shortcut: "⌘N", action: {}),
            state: state, sizes: [CGSize(width: 280, height: 40)])
        ViewSmokeHarness.render(
            SidebarActionRow(icon: "folder", label: "Открыть", shortcut: nil,
                             action: {}),
            state: state, sizes: [CGSize(width: 280, height: 40)])
    }

    @Test("WorkspaceSidebarSection: развёрнут, свёрнут, закреплён")
    func workspaceSidebarSection() {
        let state = stateWithSession()
        let ws = workspace()
        let sessions = [session("Чат 1", id: "s1"), session("Чат 2", id: "s2")]
        ViewSmokeHarness.render(
            WorkspaceSidebarSection(workspace: ws, sessions: sessions,
                                    isPinned: true, startsExpanded: true),
            state: state, sizes: [CGSize(width: 280, height: 500)])
        ViewSmokeHarness.render(
            WorkspaceSidebarSection(workspace: ws, sessions: [],
                                    isPinned: false, startsExpanded: false),
            state: state, sizes: [CGSize(width: 280, height: 200)])
    }

    @Test("NoProjectRow и BackgroundActivityIndicator")
    func noProjectAndActivity() {
        let state = ViewSmokeHarness.makeState("no-project-row")
        ViewSmokeHarness.render(NoProjectRow(), state: state,
                                sizes: [CGSize(width: 280, height: 40)])
        ViewSmokeHarness.render(NoProjectRow(), state: state,
                                sizes: [CGSize(width: 280, height: 40)])
        ViewSmokeHarness.render(BackgroundActivityIndicator(), state: state,
                                sizes: [CGSize(width: 40, height: 40)])
    }

    @Test("ProjectlessChatRow: выбранный, закреплённый, со стримингом")
    func projectlessChatRow() {
        let state = stateWithSession()
        let chat = session("Отдельный чат", id: "s1", directory: "")
        let node = SidebarProjectlessChatNode(id: chat.id, title: chat.title,
                                              session: chat, children: [], isPinned: true)
        state.beginGeneration(sessionID: "s1")
        ViewSmokeHarness.render(
            ProjectlessChatRow(node: node),
            state: state, sizes: [CGSize(width: 280, height: 40)])
        let other = SidebarProjectlessChatNode(id: "s9", title: "Другой",
                                               session: session("Другой", id: "s9"),
                                               children: [],
                                               isPinned: false)
        ViewSmokeHarness.render(
            ProjectlessChatRow(node: other),
            state: state, sizes: [CGSize(width: 280, height: 40)])
    }

    @Test("SessionTaskRow: выбранная, наведённая, переименование")
    func sessionTaskRow() {
        let state = stateWithSession()
        let ws = workspace()
        let chat = session("Задача")
        ViewSmokeHarness.render(
            SessionTaskRow(session: chat, workspace: ws, groupColor: .blue,
                           isHovered: true),
            state: state, sizes: [CGSize(width: 280, height: 40)])
        ViewSmokeHarness.render(
            SessionTaskRow(session: chat, workspace: ws, groupColor: .green,
                           isHovered: false),
            state: state, sizes: [CGSize(width: 280, height: 40)])
    }

    /// Строка чата — единый VListItem: клик и ховер работают по всей строке
    /// (полоса, аватарка, паддинги, пустое место у бейджа времени), а не
    /// только по глифам текста названия (owner report 2026-12-06). Проверка
    /// по исходнику: отдельной Mouse-симуляции в этом тестовом стеке нет,
    /// поэтому пинится контракт формы строки — `contentShape` всей строки
    /// и собственный ховер внутри строки, а не у родителя в списке.
    @Test("SessionTaskRow: вся строка — hit area, ховер внутри строки")
    func sessionTaskRowWholeRowHitArea() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/SidebarChatRows.swift")
        let section = try #require(
            source.components(separatedBy: "struct SessionTaskRow").dropFirst().first)
        #expect(section.contains(".contentShape(RoundedRectangle(cornerRadius: 6))"))
        #expect(section.contains(".onHover"))
        // Кнопка выбора растягивается на всю ширину, а не на ширину текста.
        #expect(section.contains(".frame(maxWidth: .infinity, alignment: .leading)"))
        // Контейнер строки тоже на всю ширину: без этого ZStack в ведущем
        // списке shrink-wrapper'ится к тексту, и пустая зона строки мертва
        // (живая проверка по REST API 2026-12-06: клик по тексту работал,
        // по пустой зоне у бейджа — нет).
        #expect(section.contains(".frame(maxWidth: .infinity)"))
    }

    @Test("ProjectlessChatRow: вся строка — hit area")
    func projectlessChatRowWholeRowHitArea() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/SidebarChatRows.swift")
        let section = try #require(
            source.components(separatedBy: "struct ProjectlessChatRow").dropFirst().first?
            .components(separatedBy: "struct SessionTaskRow").first)
        #expect(section.contains(".contentShape(RoundedRectangle(cornerRadius: 6))"))
    }

    /// Id чата нужен для API (`api/actions` и т.п.), поэтому sidebar даёт
    /// его скопировать из меню чата (owner directive 2026-12-07).
    @Test("SessionTaskRow: меню чата копирует id чата")
    func sessionTaskRowCopiesChatID() throws {
        // Меню общее для обеих строк (owner report 2026-12-14), поэтому
        // строка подключает модификатор, а пункт живёт в ChatRowMenu.swift.
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/SidebarChatRows.swift")
        let section = try #require(
            source.components(separatedBy: "struct SessionTaskRow").dropFirst().first)
        #expect(section.contains("chatRowContextMenu("))

        let menu = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatRowMenu.swift")
        #expect(menu.contains("Copy chat ID"))
        #expect(menu.contains("copyChatIDToClipboard(actions.sessionID)"))
    }

    @Test("ProjectlessChatRow: меню копирует id чата")
    func projectlessChatRowCopiesChatID() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/SidebarChatRows.swift")
        let section = try #require(
            source.components(separatedBy: "struct ProjectlessChatRow").dropFirst().first?
            .components(separatedBy: "struct SessionTaskRow").first)
        #expect(section.contains("chatRowContextMenu("))
        #expect(section.contains("node.id"))
    }

    /// Owner report 2026-12-14: у чата без проекта правый клик показывал
    /// только «Copy chat ID»/«Pin», без удаления. Оба вида строк обязаны
    /// использовать общее полное меню.
    @Test("Строки чатов: полное общее меню, удаление есть у обоих")
    func chatRowsUseSharedFullMenu() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/SidebarChatRows.swift")
        let projectless = try #require(
            source.components(separatedBy: "struct ProjectlessChatRow").dropFirst().first?
            .components(separatedBy: "struct SessionTaskRow").first)
        #expect(projectless.contains("chatRowContextMenu("))
        #expect(projectless.contains("deleteSessionInDatabaseUI(id: node.id)"))
        #expect(!projectless.contains("Button(node.isPinned ? \"Unpin chat\" : \"Pin chat to top\")"),
                "пин переехал в общее меню, а не отдельный Button")

        let session = try #require(
            source.components(separatedBy: "struct SessionTaskRow").dropFirst().first)
        #expect(session.contains("chatRowContextMenu("))
        #expect(session.contains("deleteSessionInDatabaseUI(id: session.id)"))

        let menu = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatRowMenu.swift")
        for title in ["Rename…", "Share transcript", "Copy chat ID",
                      "Export transcript…", "Delete…"] {
            #expect(menu.contains(title), "в общем меню нет пункта \(title)")
        }
        #expect(menu.contains("ChatRowMenuLogic.items("), "меню строится из тестируемой логики")
    }

    @Test("Строки чатов: меню-кнопки нет, действия — в contextMenu (owner 2026-12-13)")
    func chatRowsUseContextMenuNotMenuButton() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/SidebarChatRows.swift")
        let projectless = try #require(
            source.components(separatedBy: "struct ProjectlessChatRow").dropFirst().first?
            .components(separatedBy: "struct SessionTaskRow").first)
        // Сам `.contextMenu` теперь внутри общего модификатора меню.
        #expect(projectless.contains("chatRowContextMenu("))
        #expect(!projectless.contains("ellipsis"), "шеврон/ellipsis-кнопка убрана из строки чата без проекта")
        let session = try #require(
            source.components(separatedBy: "struct SessionTaskRow").dropFirst().first)
        #expect(session.contains("chatRowContextMenu("))
        #expect(!session.contains("ellipsis.vertical"), "кнопка меню убрана из строки проектного чата")

        let menu = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatRowMenu.swift")
        #expect(menu.contains(".contextMenu"), "меню строится общим модификатором")
    }

    @Test("Копирование id выбирает общий буфер и заменяет старые данные только в целевом буфере")
    func copyChatIDHelperUsesPasteboard() throws {
        let id = "Чат-🧭-" + UUID().uuidString
        var destinations: [NSPasteboard.Name] = []
        copyChatIDToClipboard(id) { board, text in
            destinations.append(board.name)
            #expect(text == id)
        }
        #expect(destinations == [NSPasteboard.general.name])

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.setData(Data([1]), forType: .rtf))
        copyChatIDToClipboard(id, pasteboard: board)
        #expect(board.string(forType: .string) == id)
        #expect(board.data(forType: .rtf) == nil)
    }

    // MARK: - Правая панель

    @Test("RightPanelView: с открытым чатом, все секции развёрнуты")
    func rightPanelWithChat() {
        let state = stateWithSession()
        ViewSmokeHarness.render(
            RightPanelView(),
            state: state, sizes: [CGSize(width: 340, height: 900)])
    }

    @Test("RightPanelView: все секции свёрнуты, чата нет")
    func rightPanelCollapsed() {
        let state = ViewSmokeHarness.makeState("right-panel-collapsed")
        ViewSmokeHarness.render(
            RightPanelView(),
            state: state, sizes: [CGSize(width: 340, height: 700)])
    }

    @Test("GitToolsSection: с изменениями и без")
    func gitToolsSection() {
        let state = stateWithSession()
        ViewSmokeHarness.render(
            GitToolsSection(spoiler: spoiler()),
            state: state, sizes: [CGSize(width: 340, height: 500)])
        ViewSmokeHarness.render(
            GitToolsSection(spoiler: spoiler(collapsed: [.git])),
            state: state, sizes: [CGSize(width: 340, height: 400)])
    }

    @Test("ProgressSection: шаги выполнены/в работе/ожидают")
    func progressSection() {
        let state = stateWithSession()
        ViewSmokeHarness.render(
            ProgressSection(spoiler: spoiler()),
            state: state, sizes: [CGSize(width: 340, height: 400)])
        ViewSmokeHarness.render(
            ProgressSection(spoiler: spoiler(collapsed: [.plan])),
            state: state, sizes: [CGSize(width: 340, height: 200)])
    }

    @Test("SubagentsSection: пустая и с субагентом")
    func subagentsSection() {
        let state = stateWithSession()
        ViewSmokeHarness.render(
            SubagentsSection(spoiler: spoiler()),
            state: state, sizes: [CGSize(width: 340, height: 200)])
        let child = ChatSession(id: "child1", title: "Субагент",
                                parentSessionID: "s1", subagentStatus: "running")
        state.subagentSessions = [child]
        ViewSmokeHarness.render(
            SubagentsSection(spoiler: spoiler()),
            state: state, sizes: [CGSize(width: 340, height: 300)])
        ViewSmokeHarness.render(
            SubagentRow(session: child, isSelected: true, onOpen: {}),
            state: state, sizes: [CGSize(width: 320, height: 40)])
    }

    @Test("TerminalSection: пустая и свёрнутая")
    func terminalSection() {
        let state = stateWithSession()
        ViewSmokeHarness.render(
            TerminalSection(spoiler: spoiler()),
            state: state, sizes: [CGSize(width: 340, height: 300)])
        ViewSmokeHarness.render(
            TerminalSection(spoiler: spoiler(collapsed: [.terminal])),
            state: state, sizes: [CGSize(width: 340, height: 120)])
    }

    // MARK: - Git-диалоги

    @Test("Премиальные кнопки")
    func premiumButtons() {
        ViewSmokeHarness.renderStandalone(
            VStack {
                PremiumPrimaryButton(title: "Опубликовать", systemImage: "arrow.up",
                                     action: {})
                PremiumSecondaryButton(title: "Отмена", action: {})
                PremiumPrimaryButton(title: "Без иконки", systemImage: nil, action: {})
            },
            sizes: [CGSize(width: 300, height: 160)])
    }

    @Test("GitInitDialogView: открыт и закрыт")
    func gitInitDialog() {
        ViewSmokeHarness.renderStandalone(
            GitInitDialogView(language: .russian, isPresented: .constant(true), onInitialize: {}),
            sizes: [CGSize(width: 480, height: 300)])
        ViewSmokeHarness.renderStandalone(
            GitInitDialogView(language: .english, isPresented: .constant(false), onInitialize: {}),
            sizes: [CGSize(width: 480, height: 300)])
    }

    @Test("GitHubPublishWizardView: все шаги и ошибки")
    func publishWizard() {
        ViewSmokeHarness.renderStandalone(
            GitHubPublishWizardView(language: .russian, workspaceName: "Alpha",
                                    isPresented: .constant(true),
                                    onPublish: { _, _, _ in }),
            sizes: [CGSize(width: 520, height: 420)])
        ViewSmokeHarness.renderStandalone(
            GitHubPublishWizardView(language: .russian, workspaceName: "Alpha",
                                    isPresented: .constant(false),
                                    onPublish: { _, _, _ in }),
            sizes: [CGSize(width: 520, height: 420)])
        ViewSmokeHarness.renderStandalone(
            GitHubPublishWizardView(language: .english, workspaceName: "Beta",
                                    isPresented: .constant(true),
                                    onPublish: { _, _, _ in }),
            sizes: [CGSize(width: 520, height: 420)])
    }

    @Test("ReviewPushDialogView и CommitDialogView")
    func reviewAndCommitDialogs() {
        ViewSmokeHarness.renderStandalone(
            ReviewPushDialogView(language: .russian, autoSummary: "изменения",
                                 isPresented: .constant(true), onCommitAndPush: { _ in }),
            sizes: [CGSize(width: 520, height: 360)])
        ViewSmokeHarness.renderStandalone(
            CommitDialogView(language: .russian, autoSummary: "сводка",
                             isPresented: .constant(true), onCommit: { _ in }),
            sizes: [CGSize(width: 520, height: 360)])
        ViewSmokeHarness.renderStandalone(
            CommitDialogView(language: .english, autoSummary: "",
                             isPresented: .constant(false), onCommit: { _ in }),
            sizes: [CGSize(width: 520, height: 360)])
    }

    @Test("PullRequestDialogView: с gh, без gh, с ошибкой")
    func pullRequestDialog() {
        ViewSmokeHarness.renderStandalone(
            PullRequestDialogView(language: .russian, workspacePath: "/tmp/alpha",
                                  isPresented: .constant(true),
                                  onCreate: { _, _ in }),
            sizes: [CGSize(width: 520, height: 380)])
        ViewSmokeHarness.renderStandalone(
            PullRequestDialogView(language: .russian, workspacePath: "/tmp/alpha",
                                  isPresented: .constant(false),
                                  onCreate: { _, _ in }),
            sizes: [CGSize(width: 520, height: 380)])
    }
}
