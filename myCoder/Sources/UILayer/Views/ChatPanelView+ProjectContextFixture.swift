#if DEBUG
import Foundation
import MyCoderCore
import MyCoderServices

/// Fixed metadata for the actual mounted /context dispatch. No configurable
/// command, arbitrary path, Git operation, provider, or live settings.
@MainActor
package final class MountedProjectContextSnapshotFixture {
    package static let providerID = "synthetic-context-provider"
    package static let modelID = "synthetic-context-model"
    package static let branch = "fixture-context-branch"
    package static let runner = "swift test"

    /// - Input: the unique synthetic fixture namespace.
    /// - Output: one fixed normalized child directory name.
    /// - What: choose no real project or arbitrary test-provided path.
    /// - Dependencies: ChatSession.normalizedPath.
    package static func projectRoot(in namespace: URL) -> String {
        ChatSession.normalizedPath(namespace.appendingPathComponent("synthetic-context-owner").path)
    }

    private let root: String
    private let delayed: Bool
    private var gate: CheckedContinuation<Void, Never>?
    package private(set) var reads = 0
    package private(set) var completedDispatches = 0
    package private(set) var readPath: String?
    package var isWaiting: Bool { gate != nil }

    package init(namespace: URL, delayed: Bool) {
        root = Self.projectRoot(in: namespace)
        self.delayed = delayed
    }

    /// - Input: the exact synthetic own AppState, scene owner and namespace.
    /// - Output: permission to use fixture metadata only.
    /// - What: never supply metadata for a real directory or foreign session/project.
    /// - Dependencies: exact UTF-8 path identity.
    func matches(state: AppState, owner: ComposerCommandPresentationOwner, namespace: URL) -> Bool {
        let same = WorkspaceSceneSelectionScope.sameBytes
        return same(root, Self.projectRoot(in: namespace)) && !FileManager.default.fileExists(atPath: root)
            && same(state.selectedProviderID, Self.providerID) && same(state.selectedModel, Self.modelID)
            && same(state.selectedWorkspace?.id, root) && same(state.selectedWorkspace?.path, root)
            && same(state.selectedSession?.directory, root)
            && same(owner.scope.projectID, root) && same(owner.scope.projectPath, root)
            && same(owner.scope.chatDirectory, root)
    }

    /// - Input: admitted local action path and exact captured owner.
    /// - Output: deterministic metadata through the actual async result path.
    /// - What: optional suspended read tests a stale completion without invoking Git.
    /// - Dependencies: fixed synthetic root, single Read and release gate.
    func read(path: String, owner: ComposerCommandPresentationOwner) async -> CommandWorkspaceSnapshot? {
        let same = WorkspaceSceneSelectionScope.sameBytes
        guard reads == 0, same(path, root), same(owner.scope.projectPath, root),
              !FileManager.default.fileExists(atPath: root) else { return nil }
        reads += 1
        readPath = path
        if delayed {
            await withCheckedContinuation { continuation in gate = continuation }
        }
        guard !Task.isCancelled, !FileManager.default.fileExists(atPath: root) else { return nil }
        return CommandWorkspaceSnapshot(root: root, remote: true, branch: Self.branch, runner: Self.runner,
            changes: [.init(path: "Sources/fixture.swift", status: "M", additions: 3, deletions: 1),
                      .init(path: "Tests/fixtureTests.swift", status: "A", additions: 2, deletions: 0)])
    }

    /// - Input: fixture-only signal after a captured read (or teardown).
    /// - Output: release the one synthetic async read, if waiting.
    /// - What: never grant action ownership; the real dispatcher's receipt decides.
    /// - Dependencies: checked continuation.
    package func releaseRead() {
        let previous = gate
        gate = nil
        previous?.resume()
    }

    /// - Input: one completed local workspace dispatch task.
    /// - Output: a monotonically increasing fixture-only completion count.
    /// - What: let tests await the actual owner check, not a guessed delay.
    /// - Dependencies: this single synthetic snapshot fixture.
    func recordDispatchFinished() { completedDispatches += 1 }
}
#endif
