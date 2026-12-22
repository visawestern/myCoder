import SwiftUI

/// Правая панель: сворачиваемые секции (консоль, гит, хромкаст, субагенты,
/// терминал, план, цель). Свёрнутость — на чат (`RightPanelSpoilerStore`).
/// Входы: выделенный чат. Выходы: вертикальный список секций.
package struct RightPanelView: View {
    @EnvironmentObject package var appState: AppState
    @StateObject private var spoilers = RightPanelSpoilerStore()

    /// Чат, к которому привязано состояние спойлеров; `nil` — панель открыта
    /// без выбранного чата.
    private var chatID: String? { appState.selectedSession?.id }

    /// Текущая свёрнутость для секций панели.
    ///
    /// Набор хранится в `UserDefaults`, но `RightPanelSpoilerStore` — это
    /// `@StateObject`, и каждая запись публикует `revision`, поэтому SwiftUI
    /// перерисовывает панель сразу после клика.
    private var binding: RightPanelSpoilerBinding {
        RightPanelSpoilerBinding(
            collapsed: spoilers.collapsed(in: chatID),
            onToggle: { section in
                // Анимация короткая и одинаковая для всех секций, чтобы
                // панель не «прыгала» при нескольких кликах подряд.
                withAnimation(.easeOut(duration: 0.15)) {
                    spoilers.toggle(section, in: chatID)
                }
            }
        )
    }
    package var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                GitToolsSection(spoiler: binding)
                Divider()
                ChromecastSection(spoiler: binding)
                Divider()
                SubagentsSection(spoiler: binding)
                Divider()
                TerminalSection(spoiler: binding)
                Divider()
                ProgressSection(spoiler: binding)
                Divider()
                GoalsSection(spoiler: binding)
            }
        }
        .background(Color.mimo.surface)
    }
}
package struct GitToolsSection: View {
    @EnvironmentObject package var appState: AppState
    /// Свёрнутость секции и клик по её заголовку.
    package let spoiler: RightPanelSpoilerBinding
    @State private var showCommitDialog = false
    @State private var showInitDialog = false
    @State private var showPublishDialog = false
    @State private var showAutoReviewDialog = false
    @State private var isGitInitialized = false
    @State private var hasRemote = false
    
    private var language: AppLanguage { appState.appLanguage }
    private var repositoryDetails: RightPanelGitPresentation? {
        RightPanelGitPresentation.visible(isInitialized: isGitInitialized) {
            let totals = appState.sessionGitTotals
            return RightPanelGitPresentation(
                branch: appState.gitBranch, branches: appState.gitBranches,
                additions: totals.additions, deletions: totals.deletions, files: appState.vcsChanges
            )
        }
    }
    private var autoSummary: String {
        CommitMessageComposer.summary(
            fileNames: appState.vcsChanges.map { ($0.path as NSString).lastPathComponent },
            insertions: appState.sessionGitTotals.additions,
            deletions: appState.sessionGitTotals.deletions
        )
    }
    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RightPanelSpoilerHeader(
                section: .git,
                title: AppLocalization.string(.gitToolsTitle, language: language),
                icon: RightPanelLayout.changesIcon,
                tint: Color.mimo.textSecondary,
                isCollapsed: spoiler.isCollapsed(.git),
                onToggle: { spoiler.toggle(.git) }
            ) {
                Button(action: refreshGit) {
                    Image(systemName: appState.isGitBusy ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                        .interfaceFont(size: 13)
                        .foregroundColor(Color.mimo.textMuted)
                        .rotationEffect(appState.isGitBusy ? .degrees(360) : .degrees(0))
                        .animation(appState.isGitBusy ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: appState.isGitBusy)
                }
                .buttonStyle(HandCursorButtonStyle())
                .disabled(appState.isGitBusy)
            }
            RightPanelSpoilerBody(isCollapsed: spoiler.isCollapsed(.git)) {
                gitBody
            }
        }
        .padding(RightPanelLayout.sectionInset)
        .onAppear {
            refreshGit()
            checkRepositoryState()
        }
        .onChange(of: appState.selectedSession?.id) { _, _ in
            refreshGit()
            checkRepositoryState()
        }
        .sheet(isPresented: $showCommitDialog) {
            CommitDialogView(
                language: language,
                autoSummary: autoSummary,
                isPresented: $showCommitDialog
            ) { message in
                Task { await appState.commitGitChanges(message: message) }
            }
        }
        .sheet(isPresented: $showInitDialog) {
            GitInitDialogView(language: language, isPresented: $showInitDialog) {
                Task { await initializeGitRepository() }
            }
        }
        .sheet(isPresented: $showPublishDialog) {
            GitHubPublishWizardView(
                language: language,
                workspaceName: appState.selectedWorkspace?.name ?? "",
                isPresented: $showPublishDialog
            ) { ghPath, repoName, isPublic in
                Task { await publishToGitHub(ghPath: ghPath, repoName: repoName, isPublic: isPublic) }
            }
        }
        .sheet(isPresented: $showAutoReviewDialog) {
            ReviewPushDialogView(
                language: language,
                autoSummary: autoSummary,
                isPresented: $showAutoReviewDialog
            ) { comment in
                Task { await reviewAndPush(comment: comment) }
            }
        }
    }

    /// Содержимое git-секции: статус, список изменений, ветка, действия.
    ///
    /// Вынесено отдельным представлением, чтобы заголовок-спойлер и тело
    /// оставались независимыми и файл не превышал лимит строк.
    @ViewBuilder
    private var gitBody: some View {
        let details = repositoryDetails
        VStack(alignment: .leading, spacing: 12) {
            if let status = appState.gitStatusMessage, !status.isEmpty,
               isGitInitialized || status.lowercased().contains("error") || status.contains("fatal") {
                Text(status)
                    .interfaceFont(size: 11)
                    .foregroundColor(status.lowercased().contains("error") || status.contains("fatal") ? Color.mimo.error : Color.mimo.textSecondary)
                    .lineLimit(3)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.mimo.backgroundAlt)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            if let details {
            HStack(spacing: 8) {
                Image(systemName: RightPanelLayout.changesIcon)
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.textMuted)
                Text(AppLocalization.string(.gitChanges, language: language))
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.textPrimary)
                Spacer()

                if details.hasChanges {
                    HStack(spacing: 8) {
                        Text("+\(details.additions)")
                            .interfaceFont(size: 12, weight: .medium)
                            .foregroundColor(Color.mimo.success)
                        Text("-\(details.deletions)")
                            .interfaceFont(size: 12, weight: .medium)
                            .foregroundColor(Color.mimo.error)
                    }
                } else {
                    Text(AppLocalization.string(.gitNoChanges, language: language))
                        .interfaceFont(size: 12)
                        .foregroundColor(Color.mimo.textMuted)
                }
            }

            if !details.files.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(details.files, id: \.path) { file in
                            HStack(spacing: 6) {
                                Text((file.path as NSString).lastPathComponent)
                                    .interfaceFont(size: 11, design: .monospaced)
                                    .foregroundColor(Color.mimo.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                if file.additions > 0 {
                                    Text("+\(file.additions)")
                                        .interfaceFont(size: 10, weight: .medium)
                                        .foregroundColor(Color.mimo.success)
                                }
                                if file.deletions > 0 {
                                    Text("-\(file.deletions)")
                                        .interfaceFont(size: 10, weight: .medium)
                                        .foregroundColor(Color.mimo.error)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 100)
            }

            HStack(spacing: 8) {
                Image(systemName: RightPanelLayout.branchIcon)
                    .interfaceFont(size: 12)
                    .foregroundColor(Color.mimo.textMuted)

                Text(AppLocalization.string(.gitBranch, language: language))
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.textPrimary)

                Spacer()

                Menu {
                    ForEach(details.branches, id: \.self) { branch in
                        Button(action: { checkout(branch) }) {
                            HStack {
                                Text(branch)
                                if branch == details.branch {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Text(details.branch)
                        .interfaceFont(size: 12, design: .monospaced)
                        .foregroundColor(Color.mimo.textPrimary)
                }
                .menuStyle(.borderlessButton)
            }
            }

            if let details {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: RightPanelLayout.commitIcon)
                            .interfaceFont(size: 12)
                            .foregroundColor(Color.mimo.textMuted)

                        Text(AppLocalization.string(.gitCommit, language: language))
                            .interfaceFont(size: 13)
                            .foregroundColor(Color.mimo.textPrimary)
                    }

                    HStack(spacing: 8) {
                        PremiumPrimaryButton(
                            title: AppLocalization.string(.gitCommit, language: language),
                            systemImage: "checkmark.circle.fill",
                            isBusy: appState.isGitBusy,
                            isEnabled: details.hasChanges
                        ) {
                            showCommitDialog = true
                        }
                        .frame(maxWidth: .infinity)

                        PremiumPrimaryButton(
                            title: AppLocalization.string(.gitReviewPush, language: language),
                            systemImage: "arrow.up.circle.fill",
                            isBusy: appState.isGitBusy,
                            isEnabled: appState.gitRepositoryPath != nil
                        ) {
                            showAutoReviewDialog = true
                        }
                        .frame(maxWidth: .infinity)
                    }
                }

                if !hasRemote {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "globe")
                                .interfaceFont(size: 12)
                                .foregroundColor(Color.mimo.textMuted)

                            Text(AppLocalization.string(.gitPublish, language: language))
                                .interfaceFont(size: 13)
                                .foregroundColor(Color.mimo.textPrimary)
                        }

                        PremiumPrimaryButton(
                            title: AppLocalization.string(.gitPublishToGithub, language: language),
                            systemImage: "arrow.up.forward.app.fill",
                            isBusy: appState.isGitBusy
                        ) {
                            showPublishDialog = true
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "folder.badge.plus")
                            .interfaceFont(size: 12)
                            .foregroundColor(Color.mimo.textMuted)

                        Text(AppLocalization.string(.gitInitialize, language: language))
                            .interfaceFont(size: 13)
                            .foregroundColor(Color.mimo.textPrimary)
                    }

                    PremiumPrimaryButton(
                        title: AppLocalization.string(.gitInitTitle, language: language),
                        systemImage: "plus.circle.fill",
                        isBusy: appState.isGitBusy
                    ) {
                        showInitDialog = true
                    }
                    .frame(maxWidth: .infinity)
                    .help(appState.gitStatusMessage ?? AppLocalization.string(.gitInitialize, language: language))
                }
            }
        }
    }
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: планирует git-обновление для выбранной сессии или глобально.
    /// - Dependencies: `appState.scheduleGitRefresh`.
    private func refreshGit() {
        if let sessionID = appState.selectedSession?.id {
            appState.scheduleGitRefresh(sessionID: sessionID)
        } else {
            appState.scheduleGitRefresh()
        }
    }
    
    /// - Input: ветка.
    /// - Output: нет.
    /// - What: запускает checkout в appState.
    /// - Dependencies: `appState.checkoutGitBranch`.
    private func checkout(_ branch: String) {
        Task { await appState.checkoutGitBranch(branch) }
    }
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: проверяет `.git` и remote у выбранного проекта и обновляет флаги.
    /// - Dependencies: `appState.selectedWorkspace`, `isGitInitialized`, `hasRemote`.
    private func checkRepositoryState() {
        guard let path = appState.selectedWorkspace?.path else {
            isGitInitialized = false
            hasRemote = false
            return
        }
        let gitPath = (path as NSString).appendingPathComponent(".git")
        isGitInitialized = FileManager.default.fileExists(atPath: gitPath)
        guard isGitInitialized else {
            hasRemote = false
            return
        }
        Task.detached(priority: .utility) {
            let remotes = (try? GitRepository.remotes(in: path)) ?? []
            await MainActor.run {
                hasRemote = !remotes.isEmpty
            }
        }
    }
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: инициализирует git-репозиторий с индикатором занятости и сообщением.
    /// - Dependencies: `appState.beginGitBusy`, `appState.gitStatusMessage`.
    private func initializeGitRepository() async {
        guard let path = appState.selectedWorkspace?.path else { return }
        
        await MainActor.run {
            appState.beginGitBusy()
            appState.gitStatusMessage = "Initializing Git repository..."
        }
        
        do {
            _ = try await Task.detached(priority: .utility) {
                try GitRepository.run(["init"], in: path)
            }.value
            await MainActor.run {
                appState.endGitBusy()
                appState.gitStatusMessage = "Git repository initialized successfully"
                checkRepositoryState()
            }
        } catch {
            await MainActor.run {
                appState.endGitBusy()
                appState.gitStatusMessage = "Failed to initialize Git: \(error.localizedDescription)"
            }
        }
    }
    
    /// - Input: gh, имя репозитория, видимость.
    /// - Output: нет.
    /// - What: публикует workspace на GitHub и перепроверяет состояние.
    /// - Dependencies: `appState.publishWorkspaceToGitHub`, `checkRepositoryState`.
    private func publishToGitHub(ghPath: String, repoName: String, isPublic: Bool) async {
        await appState.publishWorkspaceToGitHub(ghPath: ghPath, repoName: repoName, isPublic: isPublic)
        checkRepositoryState()
    }
    
    /// - Input: комментарий пользователя.
    /// - Output: нет.
    /// - What: составляет сообщение коммита, коммитит и пушит.
    /// - Dependencies: `CommitMessageComposer`, `appState.commitGitChanges`, `appState.pushGitChanges`.
    private func reviewAndPush(comment: String) async {
        let message = CommitMessageComposer.compose(userComment: comment, summary: autoSummary)
        let commitSuccess = await appState.commitGitChanges(message: message)
        if commitSuccess {
            await appState.pushGitChanges()
        } else {
            await MainActor.run {
                appState.gitStatusMessage = "Commit failed — push was skipped."
            }
        }
    }
}


package struct ProgressSection: View {
    @EnvironmentObject package var appState: AppState
    /// Свёрнутость секции и клик по её заголовку.
    package let spoiler: RightPanelSpoilerBinding
    /// Полный план отдельным диалогом (owner 2026-12-08): в компактной
    /// секции пункты обрезаны до двух строк и не читаются.
    @State private var showPlanDialog = false

    private var language: AppLanguage { appState.appLanguage }
    
    private var steps: [TaskStep] { appState.currentSteps }
    private var progress: TaskProgress { TaskProgress(steps: steps) }
    private var hasRealSteps: Bool { !steps.isEmpty }
    private var currentStepID: TaskStep.ID? { PlanListLogic.currentStepID(steps: steps) }
    
    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RightPanelSpoilerHeader(
                section: .plan,
                title: AppLocalization.string(.planTitle, language: language),
                icon: RightPanelLayout.stepInProgressIcon,
                tint: Color.mimo.brand,
                isCollapsed: spoiler.isCollapsed(.plan),
                count: hasRealSteps ? steps.count : nil,
                onToggle: { spoiler.toggle(.plan) }
            ) {
                if hasRealSteps {
                    HStack(spacing: 6) {
                        Text(progress.formatted)
                            .interfaceFont(size: 12)
                            .foregroundColor(Color.mimo.textMuted)
                        Button(action: { showPlanDialog = true }) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .interfaceFont(size: 10)
                                .foregroundColor(Color.mimo.textMuted)
                        }
                        .buttonStyle(HandCursorButtonStyle())
                        .help(L.t(AppLocalizationKey.locPlanOpenFull))
                    }
                }
            }

            RightPanelSpoilerBody(isCollapsed: spoiler.isCollapsed(.plan)) {
                if hasRealSteps {
                    planList
                } else {
                    placeholderRow
                }
            }
        }
        .padding(RightPanelLayout.sectionInset)
        .sheet(isPresented: $showPlanDialog) {
            planDialog
        }
    }

    /// Полный план отдельным диалогом: все пункты с прокруткой и полным текстом.
    private var planDialog: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: RightPanelLayout.stepInProgressIcon)
                    .foregroundColor(Color.mimo.brand)
                Text(AppLocalization.string(.planTitle, language: language))
                    .interfaceFont(size: 15, weight: .semibold)
                    .foregroundColor(Color.mimo.textPrimary)
                Text(progress.formatted)
                    .interfaceFont(size: 12)
                    .foregroundColor(Color.mimo.textMuted)
                Spacer(minLength: 0)
                Button(action: { showPlanDialog = false }) {
                    Image(systemName: "xmark")
                        .interfaceFont(size: 11, weight: .semibold)
                        .foregroundColor(Color.mimo.textSecondary)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t(AppLocalizationKey.locCancel))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(steps) { step in
                        progressRow(step: step, fullText: true)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.mimo.surface)
        .frame(minWidth: 560, idealWidth: 640, maxWidth: 760, minHeight: 460, idealHeight: 560, maxHeight: 760)
    }
    
    /// Fixed-height list: at most ten rows are visible and longer plans scroll
    /// inside this viewport (user directive 2026-11-13). The list follows the
    /// current step without animating, so plan updates never "rush" the panel.
    private var planList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical,
                       showsIndicators: PlanListLogic.shouldScroll(total: steps.count)) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(steps) { step in
                        progressRow(step: step)
                            .frame(height: PlanListLogic.rowHeight, alignment: .top)
                            .id(step.id)
                    }
                }
            }
            .frame(height: PlanListLogic.listHeight(total: steps.count))
            .clipped()
            .onAppear { revealCurrentStep(proxy: proxy) }
            .onChange(of: currentStepID) { _, _ in
                revealCurrentStep(proxy: proxy)
            }
        }
    }
    
    /// Center the current plan step after the lazy list has real rows.
    ///
    /// - Parameter proxy: plan list scroll proxy.
    /// - Input: `proxy` — ScrollViewProxy
    /// - Output: нет
    /// - What: Center the current plan step after the lazy list has real rows.
    /// - Dependencies: `ScrollViewProxy`, `DispatchQueue.main`
    private func revealCurrentStep(proxy: ScrollViewProxy) {
        guard let id = currentStepID else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(id, anchor: .center)
        }
    }
    
    private var placeholderRow: some View {
        HStack(spacing: 6) {
            Image(systemName: RightPanelLayout.stepWaitingIcon)
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.textMuted)
            Text(AppLocalization.string(.noStepsYet, language: language))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
        }
    }
    
}
