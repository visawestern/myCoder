import SwiftUI

// MARK: - Publish wizard

package struct GitHubPublishWizardView: View {
    package let language: AppLanguage
    package let workspaceName: String
    @Binding package var isPresented: Bool
    package var isCurrent: @MainActor () -> Bool = { true }
    /// Called with (ghPath, repoName, isPublic) once the user confirms publishing.
    package var onPublish: (String, String, Bool) -> Void

    @State private var step: GitPublishStep?
    @State private var ghPath: String?
    @State private var repoName = ""
    @State private var isPublic = false
    @State private var isBusy = false
    @State private var errorText: String?
    @State private var signInCode: String?

    package var body: some View {
        PremiumDialogChrome(
            icon: stepIcon,
            title: stepTitle,
            subtitle: stepSubtitle
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let errorText, !errorText.isEmpty {
                    Text(errorText)
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.error)
                        .fixedSize(horizontal: false, vertical: true)
                }

                switch step {
                case nil:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("…")
                            .interfaceFont(size: 12)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                case .installCLI:
                    Link(
                        AppLocalization.string(.gitOpenGitHubDocs, language: language),
                        destination: GitPublishFlowLogic.manualInstallURL
                    )
                    .interfaceFont(size: 11)
                    .disabled(!isCurrent())
                case .signIn:
                    if let signInCode {
                        HStack(spacing: 8) {
                            Text(signInCode)
                                .interfaceFont(size: 20, weight: .bold, design: .monospaced)
                                .foregroundColor(Color.mimo.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.mimo.backgroundAlt)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            Spacer(minLength: 0)
                        }
                    }
                case .publishForm:
                    VStack(alignment: .leading, spacing: 8) {
                        Text(AppLocalization.string(.gitRepoName, language: language))
                            .interfaceFont(size: 11, weight: .medium)
                            .foregroundColor(Color.mimo.textSecondary)
                        TextField(
                            AppLocalization.string(.gitRepoName, language: language),
                            text: $repoName
                        )
                        .textFieldStyle(.roundedBorder)

                        Picker(AppLocalization.string(.gitVisibility, language: language), selection: $isPublic) {
                            Text(AppLocalization.string(.gitPrivate, language: language)).tag(false)
                            Text(AppLocalization.string(.gitPublic, language: language)).tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }
            }
        } actions: {
            PremiumSecondaryButton(title: AppLocalization.string(.gitCancel, language: language)) {
                isPresented = false
            }

            switch step {
            case nil:
                EmptyView()
            case .installCLI:
                PremiumPrimaryButton(
                    title: AppLocalization.string(.gitInstallGHButton, language: language),
                    systemImage: "shippingbox.fill",
                    isBusy: isBusy,
                    isEnabled: isCurrent()
                ) {
                    runInstall()
                }
            case .signIn:
                PremiumPrimaryButton(
                    title: AppLocalization.string(.gitSignInButton, language: language),
                    systemImage: "person.badge.key.fill",
                    isBusy: isBusy,
                    isEnabled: isCurrent()
                ) {
                    runSignIn()
                }
            case .publishForm:
                PremiumPrimaryButton(
                    title: AppLocalization.string(.gitCreateAndPush, language: language),
                    systemImage: "arrow.up.circle.fill",
                    isBusy: isBusy,
                    isEnabled: isCurrent() && GitPublishFlowLogic.isValidRepoName(repoName)
                ) {
                    guard isCurrent(), let ghPath else { return }
                    onPublish(ghPath, repoName.trimmingCharacters(in: .whitespacesAndNewlines), isPublic)
                    isPresented = false
                }
            }
        }
        .task {
            guard isCurrent() else { return }
            repoName = GitPublishFlowLogic.suggestedRepoName(from: workspaceName)
            await detect()
        }
    }

    private var stepIcon: String {
        switch step {
        case .installCLI: return "shippingbox"
        case .signIn: return "person.crop.circle.badge.checkmark"
        default: return "arrow.up.forward.app"
        }
    }

    private var stepTitle: String {
        switch step {
        case .installCLI: return AppLocalization.string(.gitInstallGHTitle, language: language)
        case .signIn: return AppLocalization.string(.gitSignInTitle, language: language)
        default: return AppLocalization.string(.gitPublishTitle, language: language)
        }
    }

    private var stepSubtitle: String? {
        switch step {
        case .installCLI: return AppLocalization.string(.gitInstallGHSubtitle, language: language)
        case .signIn: return AppLocalization.string(.gitSignInSubtitle, language: language)
        case .publishForm: return nil
        case nil: return nil
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: проверяет наличие gh, сохраняет путь и вычисляет шаг флоу.
    /// - Dependencies: `GitHubCLIService.detect`, `GitPublishFlowLogic.step`.
    private func detect() async {
        guard !Task.isCancelled, isCurrent() else { return }
        let result = await GitHubCLIService.detect()
        guard !Task.isCancelled, isCurrent() else { return }
        ghPath = result.ghPath
        step = GitPublishFlowLogic.step(for: result.status)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: ставит gh через Homebrew и обновляет шаг/ошибку.
    /// - Dependencies: `GitHubCLIService.installViaHomebrew`, `isBusy`, `errorText`.
    private func runInstall() {
        guard isCurrent() else { return }
        isBusy = true
        errorText = nil
        Task {
            guard !Task.isCancelled, isCurrent() else { return }
            do {
                try await GitHubCLIService.installViaHomebrew()
                await detect()
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                errorText = error.localizedDescription
            }
            guard !Task.isCancelled, isCurrent() else { return }
            isBusy = false
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: запускает вход через gh и показывает код пользователю.
    /// - Dependencies: `GitHubCLIService`, `ghPath`, `signInCode`.
    private func runSignIn() {
        guard isCurrent(), let ghPath else { return }
        isBusy = true
        errorText = nil
        signInCode = nil
        Task {
            guard !Task.isCancelled, isCurrent() else { return }
            do {
                try await GitHubCLIService.signIn(ghPath: ghPath) { code in
                    guard isCurrent() else { return }
                    signInCode = code
                }
                await detect()
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                errorText = error.localizedDescription
            }
            guard !Task.isCancelled, isCurrent() else { return }
            signInCode = nil
            isBusy = false
        }
    }
}

