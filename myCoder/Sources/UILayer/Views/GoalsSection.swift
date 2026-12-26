import SwiftUI
import Foundation

/// Right-panel «ЦЕЛЬ» section, redesigned for visual clarity:
///
/// - a section header with a target icon, a count badge and an explicit
///   «add» affordance (the goal is creatable from the interface, not only via
///   `/goal`);
/// - one card per goal with a coloured status rail, a readable status chip
///   (dot + label, never colour alone), a progress bar and an expandable plan;
/// - a primary action button for the goal's main transition (Старт/Продолжить)
///   plus a separated, two-step destructive delete;
/// - a centred empty state with a call to action instead of a dead grey box.
///
/// Reads and writes the disk-backed GoalStore (`~/.mycoder/goals.json`), so it
/// always reflects the same data the `/goal` command and auto-verification use.
package struct GoalsSection: View {
    @EnvironmentObject package var appState: AppState
    /// Свёрнутость секции и клик по её заголовку.
    package let spoiler: RightPanelSpoilerBinding
    @State private var goals: [UserGoal] = []
    @State private var isCreating = false
    @State private var newGoalTitle = ""

    private var language: AppLanguage { appState.appLanguage }
    private var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// Scope of the ЦЕЛЬ section: the chat's project, the selected workspace,
    /// or nothing. The goal cards below are filtered by it so a goal never
    /// floats across chats (user directive 2026-11-08).
    private var goalContext: GoalContext {
        GoalContextLogic.context(
            chatID: appState.selectedSession?.id,
            sessionDirectory: appState.selectedSession?.directory,
            selectedWorkspacePath: appState.selectedWorkspace?.path
        )
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            RightPanelSpoilerBody(isCollapsed: spoiler.isCollapsed(.goal)) {
                if isCreating {
                    creationRow
                }

                if goals.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 8) {
                        ForEach(goals) { goal in
                            GoalRow(
                                goal: goal,
                                language: language,
                                // Относительные пути резолвятся от корня проекта,
                                // а для чат-целей без projectPath — от рабочей
                                // папки её чата или выбранного проекта.
                                projectRoot: goal.projectPath
                                    ?? goalContext.projectPath
                                    ?? appState.sessions.first(where: { $0.id == goal.chatID })?.directory
                                    ?? appState.selectedWorkspace?.path,
                                onAction: { action in apply(action, to: goal) },
                                onEdit: { newTitle in applyEdit(newTitle, to: goal) }
                            )
                            .disabled(appState.environment.isBusyInAnotherWindow(goal.chatID ?? goalContext.chatID))
                        }
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .init("myCoderGoalStoreChanged"))) { _ in
            reload()
        }
        .onChange(of: goalContext) { _, _ in
            reload()
        }
        // The section must not absorb the panel's leftover height: the goal
        // cards keep their natural size and the panel's Spacer takes the rest.
        .fixedSize(horizontal: false, vertical: true)
        // Тот же отступ, что у остальных секций панели (гит/хромкаст/
        // субагенты/терминал/план): без него заголовок и пустое состояние
        // липли к краю панели — секция «Цель» была единственной без отступа.
        .padding(RightPanelLayout.sectionInset)
    }

    // MARK: - Header

    private var header: some View {
        RightPanelSpoilerHeader(
            section: .goal,
            title: L.t(AppLocalizationKey.locGoalTitle),
            icon: "target",
            tint: Color.mimo.brand,
            isCollapsed: spoiler.isCollapsed(.goal),
            count: goals.count,
            onToggle: { spoiler.toggle(.goal) }
        ) {
            Button(action: { withAnimation(.easeOut(duration: 0.15)) { reload() } }) {
                Image(systemName: "arrow.clockwise")
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(AppLocalizationKey.locGoalRefresh))
            Button(action: { withAnimation(.easeOut(duration: 0.15)) { isCreating.toggle() } }) {
                Image(systemName: isCreating ? "xmark" : "plus")
                    .interfaceFont(size: 11, weight: .bold)
                    .foregroundColor(isCreating ? Color.mimo.textSecondary : Color.mimo.surface)
                    .frame(width: 22, height: 22)
                    .background(isCreating ? Color.mimo.backgroundAlt : Color.mimo.brand)
                    .clipShape(Circle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(AppLocalizationKey.locGoalNew))
        }
    }

    // MARK: - Creation

    private var creationRow: some View {
        HStack(spacing: 6) {
            TextField(L.t(AppLocalizationKey.locGoalNewPlaceholder), text: $newGoalTitle)
                .textFieldStyle(PlainTextFieldStyle())
                .interfaceFont(size: 12)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color.mimo.input)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.mimo.border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .onSubmit(createGoal)
            Button(action: createGoal) {
                Text(L.t(AppLocalizationKey.locGoalAdd))
                    .interfaceFont(size: 11, weight: .semibold)
                    .foregroundColor(Color.mimo.surface)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(canCreate ? Color.mimo.brand : Color.mimo.textMuted)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(HandCursorButtonStyle())
            .disabled(!canCreate)
        }
    }

    private var canCreate: Bool {
        !appState.environment.isBusyInAnotherWindow(goalContext.chatID)
            && !newGoalTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: создаёт цель из trimmed-заголовка, привязывая её к текущему чату.
    /// - Dependencies: `newGoalTitle`, `goalContext`, `GoalStore`.
    private func createGoal() {
        let trimmed = newGoalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let context = goalContext
        guard appState.canModifyWorkspaceChat(context.chatID) else { return }
        // Создание из открытого чата привязывает цель к ЭТОМУ чату и
        // запускает её здесь (owner 2026-12-08: раньше «+» уводил текст
        // цели в новый standalone-чат — «доделай план» из N3 уехал в чужие
        // сессии). Тот же путь, что у API/слэш-команды: GoalService.apply.
        guard let outcome = try? GoalService.apply(
            .create(title: trimmed), homeDirectory: home,
            language: language, context: context),
              let goalID = outcome.createdGoalID else { return }
        if let chatID = context.chatID {
            _ = appState.environment.launchWorkspaceGoal(
                goalID: goalID, homeDirectory: home,
                language: language, fallbackChatID: chatID)
        } else if let goal = outcome.goals.first(where: { $0.id == goalID }) {
            // Нет открытого чата в контексте — прежний выделенный чат.
            launchInDedicatedChat(goal)
        }
        newGoalTitle = ""
        withAnimation(.easeOut(duration: 0.15)) {
            isCreating = false
            reload()
        }
    }

    /// - Input: `goal` — цель без чата (или любая цель для прямого запуска).
    /// - Output: нет — создан чат цели, он выбран, цель запущена в нём.
    /// - What: сайдбарный запуск никогда не пишет промпт цели в чужой
    ///   открытый чат: сначала отдельный чат, затем launch с его id.
    /// - Dependencies: `AppState.createStandaloneSession/selectSession`, `GoalLauncher`.
    private func launchInDedicatedChat(_ goal: UserGoal) {
        let session = appState.createStandaloneSession(title: goal.title)
        appState.selectSession(session)
        _ = appState.environment.launchWorkspaceGoal(
            goalID: goal.id,
            homeDirectory: home,
            language: language,
            fallbackChatID: session.id
        )
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "target")
                .interfaceFont(size: 20, weight: .light)
                .foregroundColor(Color.mimo.brand)
                .padding(10)
                .background(Color.mimo.brand.opacity(0.10))
                .clipShape(Circle())
            Text(L.t(AppLocalizationKey.locGoalEmpty))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: { withAnimation(.easeOut(duration: 0.15)) { isCreating = true } }) {
                Text(L.t(AppLocalizationKey.locGoalCreate))
                    .interfaceFont(size: 11, weight: .semibold)
                    .foregroundColor(Color.mimo.surface)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.mimo.brand)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(HandCursorButtonStyle())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 12)
        .background(Color.mimo.backgroundAlt.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Data

    /// - Input: нет.
    /// - Output: нет.
    /// - What: перечитывает цели и оставляет видимые для контекста.
    /// - Dependencies: `GoalContextLogic.visibleGoals`, `GoalStore.load`, `home`.
    private func reload() {
        let visible = GoalContextLogic.visibleGoals(
            GoalStore.load(homeDirectory: home),
            context: goalContext
        )
        // Только при реальной смене: уведомления стора ходят на каждом
        // goal-ходе, и равные присвоения разгоняли цикл обновлений.
        if goals != visible {
            goals = visible
        }
    }

    /// - Input: действие строки и цель.
    /// - Output: нет.
    /// - What: запускает/возобновляет в чате цели, открывает новый чат и обрабатывает остальные действия.
    /// - Dependencies: `GoalRow.Action`, `UserGoal`, `GoalStore`.
    private func apply(_ action: GoalRow.Action, to goal: UserGoal) {
        guard appState.canModifyWorkspaceChat(goal.chatID ?? goalContext.chatID) else { return }
        switch action {
        case .start, .resume:
            // Старт/возобновление — в чате самой цели: привязанную цель
            // открываем в её чате, непривязанную ведём в новый отдельный.
            if let chatID = goal.chatID,
               let session = appState.sessions.first(where: { $0.id == chatID }) {
                appState.selectSession(session)
                _ = appState.environment.launchWorkspaceGoal(
                    goalID: goal.id,
                    homeDirectory: home,
                    language: language,
                    fallbackChatID: chatID
                )
            } else if let chatID = goalContext.chatID {
                // Непривязанная цель из панели этого чата стартует здесь же
                // и привязывается к нему (GoalLauncher.bind), а не в новом.
                _ = appState.environment.launchWorkspaceGoal(
                    goalID: goal.id,
                    homeDirectory: home,
                    language: language,
                    fallbackChatID: chatID
                )
            } else {
                launchInDedicatedChat(goal)
            }
        case .pause:
            _ = try? GoalStore.setState(id: goal.id, state: .paused, homeDirectory: home)
        case .delete:
            _ = try? GoalStore.remove(id: goal.id, homeDirectory: home)
        }
        withAnimation(.easeOut(duration: 0.15)) { reload() }
    }

    /// - Input: новый заголовок и цель.
    /// - Output: нет.
    /// - What: обновляет title в store и анимированно перезагружает список.
    /// - Dependencies: `GoalStore.updateTitle`, `reload`.
    private func applyEdit(_ newTitle: String, to goal: UserGoal) {
        guard appState.canModifyWorkspaceChat(goal.chatID ?? goalContext.chatID) else { return }
        _ = try? GoalStore.updateTitle(id: goal.id, title: newTitle, homeDirectory: home)
        withAnimation(.easeOut(duration: 0.15)) { reload() }
    }
}
