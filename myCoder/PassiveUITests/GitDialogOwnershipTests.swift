import Foundation
import Testing
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("Read-only Git dialogue presentation ownership")
struct GitDialogOwnershipTests {
    @Test("A cached root is not a proof of the repository for another workspace or visit")
    func boundRootCannotMoveBetweenProjects() {
        let visit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let returned = WorkspaceSceneBackendVisit(projectOwnershipEpoch: visit.projectOwnershipEpoch, chatOwnershipEpoch: 3)
        let workspace = "/synthetic/\u{00e9}/subdirectory"
        let equiv = workspace.decomposedStringWithCanonicalMapping
        let binding = GitRepositoryPresentationBinding(root: "/synthetic/\u{00e9}", workspacePath: workspace,
                                                        backendVisit: visit)
        #expect(binding.matches(root: binding.root, workspacePath: workspace, backendVisit: visit))
        #expect(!binding.matches(root: binding.root, workspacePath: "/synthetic/other", backendVisit: visit))
        #expect(!binding.matches(root: binding.root, workspacePath: equiv, backendVisit: visit))
        #expect(!binding.matches(root: "/synthetic/other", workspacePath: workspace, backendVisit: visit))
        #expect(!binding.matches(root: binding.root, workspacePath: workspace, backendVisit: returned))
    }

    @Test("Opening a commit, PR or publish confirmation is not submission; cancel and stale requests cannot submit")
    func explicitConfirmationReceipt() throws {
        let database = DatabaseManager.createInMemory()
        let generation = try #require(database.startupReadReceipt)
        let storage = try #require(database.localCommandStorageStamp(expectedGeneration: generation))
        let scope = WorkspaceSceneSelectionScope(projectID: "project", projectPath: "/synthetic",
                                                 chatID: "chat", chatDirectory: "/synthetic")
        let visit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let owner = GitDialogOwner(scope: scope, backendVisit: visit, repositoryVisit: UUID(),
                                   bridgeIdentity: ObjectIdentifier(database), storage: storage)
        for action in [GitUIAction.openCommitComposer, .createPullRequest, .openPublishWizard] {
            let initial = PendingGitPresentation(action: action, owner: owner)
            let receipt = GitDialogConfirmationReceipt(action: action, requestID: initial.id)
            var pending: PendingGitPresentation? = initial
            var submitted = 0
            var dismissed = 0
            // Present the routed sheet without an operation or confirmation.
            #expect(receipt.matches(pending: pending, sceneIsCurrent: true))
            #expect(submitted == 0 && dismissed == 0)
            // Cancel (the same binding path as sheet dismissal) and attempt its retired callback.
            let didDismiss = receipt.dismiss(pending: pending, sceneIsCurrent: true) {
                pending = nil
                dismissed += 1
            }
            #expect(didDismiss && pending == nil && dismissed == 1)
            let cancelledSubmit = receipt.confirm(pending: pending, sceneIsCurrent: true) { submitted += 1 }
            #expect(!cancelledSubmit && submitted == 0)
            // A new request for the same action and owner has its own presentation nonce.
            let replacement = PendingGitPresentation(action: action, owner: owner)
            pending = replacement
            let oldDismiss = receipt.dismiss(pending: pending, sceneIsCurrent: true) { pending = nil }
            let oldSubmit = receipt.confirm(pending: pending, sceneIsCurrent: true) { submitted += 1 }
            #expect(!oldDismiss && !oldSubmit && pending?.id == replacement.id && submitted == 0)
            let current = GitDialogConfirmationReceipt(action: action, requestID: replacement.id)
            let staleScene = current.confirm(pending: pending, sceneIsCurrent: false) { submitted += 1 }
            let unavailable = GitDialogConfirmationReceipt(action: action, requestID: nil)
            let nilReceipt = unavailable.confirm(pending: pending, sceneIsCurrent: true) { submitted += 1 }
            let wrong = GitDialogConfirmationReceipt(action: .openReviewDialog, requestID: replacement.id)
            let wrongAction = wrong.confirm(pending: pending, sceneIsCurrent: true) { submitted += 1 }
            #expect(!staleScene && !nilReceipt && !wrongAction && submitted == 0)
            // Only the current explicit button reaches a fake callback; no Git/CLI is injected.
            let accepted = current.confirm(pending: pending, sceneIsCurrent: true) { submitted += 1 }
            #expect(accepted && submitted == 1)
            let acknowledged = current.dismiss(pending: pending, sceneIsCurrent: true) { pending = nil }
            let duplicate = current.confirm(pending: pending, sceneIsCurrent: true) { submitted += 1 }
            #expect(acknowledged && !duplicate && pending == nil && submitted == 1)
        }
    }

    @Test("An identical branch after a move back is not the original repository visit")
    func gitBranchRoundTripRotatesOwner() throws {
        let git = GitPanelState()
        let database = DatabaseManager.createInMemory()
        let generation = try #require(database.startupReadReceipt)
        let storage = try #require(database.localCommandStorageStamp(expectedGeneration: generation))
        let scope = WorkspaceSceneSelectionScope(projectID: "project", projectPath: "/synthetic",
                                                 chatID: "chat", chatDirectory: "/synthetic")
        let backend = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        func owner() -> GitDialogOwner {
            GitDialogOwner(scope: scope, backendVisit: backend, repositoryVisit: git.repositoryVisit,
                           bridgeIdentity: ObjectIdentifier(database), storage: storage)
        }
        let originalOwner = owner()
        let first = PendingGitPresentation(action: .openReviewDialog, owner: originalOwner)
        let replacement = PendingGitPresentation(action: .openReviewDialog, owner: originalOwner)
        #expect(first.id != replacement.id)
        git.gitBranch = "main"
        #expect(owner() == originalOwner)
        git.gitBranch = "other"
        git.gitBranch = "main"
        #expect(owner() != first.owner)
        git.gitRepositoryPath = "/synthetic/repo"
        let originalRepository = owner()
        git.gitRepositoryPath = "/synthetic/other"
        git.gitRepositoryPath = "/synthetic/repo"
        #expect(owner() != originalRepository)
    }
}
