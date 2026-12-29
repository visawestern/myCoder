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
