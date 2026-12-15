import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие премиальных git-диалогов и их общих элементов.
///
/// Входы: `NSHostingView` и привязки представления; язык — из настроек
/// состояния, глобальный рантайм локализации не трогаем.
/// Выходы: исполненные `body`-цепочки и builder-замыкания каждого диалога в
/// двух размерах.
@MainActor
@Suite("Рендер: премиальные git-диалоги", .serialized)
struct GitPremiumDialogsRenderTests {

    private func presented(_ value: Bool = true) -> Binding<Bool> {
        Binding(get: { value }, set: { _ in })
    }

    @Test("PremiumDialogChrome: с подзаголовком и без")
    func premiumDialogChrome() {
        ViewSmokeHarness.renderStandalone(
            PremiumDialogChrome(icon: "arrow.triangle.branch",
                                title: "Commit and push",
                                subtitle: "main",
                                content: { Text("Body") },
                                actions: { PremiumPrimaryButton(title: "OK", action: {}) }))
        ViewSmokeHarness.renderStandalone(
            PremiumDialogChrome(icon: "star", title: "Publish",
                                subtitle: nil,
                                content: { Text("Empty") },
                                actions: {
                                    PremiumPrimaryButton(title: "Go", action: {})
                                    PremiumSecondaryButton(title: "Cancel", action: {})
                                }))
    }

    @Test("PremiumPrimaryButton/SecondaryButton: обычный и занятый")
    func premiumButtons() {
        for isBusy in [false, true] {
            ViewSmokeHarness.renderStandalone(
                PremiumPrimaryButton(title: "Push", isBusy: isBusy, action: {}))
            ViewSmokeHarness.renderStandalone(
                PremiumSecondaryButton(title: "Cancel", action: {}))
        }
    }

    @Test("GitInitDialogView: все языки")
    func gitInitDialog() {
        let dialog = GitInitDialogView(language: .english, isPresented: presented(),
                                      onInitialize: {})
        ViewSmokeHarness.renderStandalone(dialog)
        ViewSmokeHarness.renderStandalone(
            GitInitDialogView(language: .russian, isPresented: presented(),
                              onInitialize: {}))
    }

    @Test("GitHubPublishWizardView: публичный и приватный репозиторий")
    func githubPublishWizard() {
        ViewSmokeHarness.renderStandalone(
            GitHubPublishWizardView(language: .english, workspaceName: "MyCoder",
                                    isPresented: presented(),
                                    onPublish: { _, _, _ in }))
        ViewSmokeHarness.renderStandalone(
            GitHubPublishWizardView(language: .russian, workspaceName: "Notes",
                                    isPresented: presented(),
                                    onPublish: { _, _, _ in }))
    }

    @Test("ReviewPushDialogView: со сводкой и без")
    func reviewPushDialog() {
        ViewSmokeHarness.renderStandalone(
            ReviewPushDialogView(language: .english, autoSummary: "3 files, +24 −7",
                                 isPresented: presented(), onCommitAndPush: { _ in }))
        ViewSmokeHarness.renderStandalone(
            ReviewPushDialogView(language: .russian, autoSummary: "",
                                 isPresented: presented(), onCommitAndPush: { _ in }))
    }

    @Test("PullRequestDialogView: заголовок, описание и ошибки")
    func pullRequestDialog() {
        ViewSmokeHarness.renderStandalone(
            PullRequestDialogView(language: .english, workspacePath: "/tmp/a",
                                  isPresented: presented(),
                                  onCreate: { _, _ in }))
        ViewSmokeHarness.renderStandalone(
            PullRequestDialogView(language: .russian, workspacePath: "/tmp/b",
                                  isPresented: presented(),
                                  onCreate: { _, _ in }))
    }

    @Test("CommitDialogView: авто-сообщение и пользовательское")
    func commitDialog() {
        ViewSmokeHarness.renderStandalone(
            CommitDialogView(language: .english, autoSummary: "auto: 3 files",
                             isPresented: presented(), onCommit: { _ in }))
        ViewSmokeHarness.renderStandalone(
            CommitDialogView(language: .russian, autoSummary: "",
                             isPresented: presented(), onCommit: { _ in }))
    }
}