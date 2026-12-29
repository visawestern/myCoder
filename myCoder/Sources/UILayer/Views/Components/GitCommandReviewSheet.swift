import SwiftUI
import MyCoderServices

/// A review never mutates the working tree, commits or pushes.
struct GitCommandReviewSheet: View {
    @EnvironmentObject private var appState: AppState
    let path: String
    let requestID: UUID?
    @Binding var isPresented: Bool
    let isCurrent: @MainActor () -> Bool
    private var ru: Bool { appState.appLanguage == .russian }
    private var stillOwnsReview: Bool {
        guard let requestID, appState.pendingGitPresentation?.id == requestID else { return false }
        return isCurrent() && WorkspaceSceneSelectionScope.sameBytes(path, appState.selectedWorkspace?.path)
    }

    var body: some View {
        GitReviewPreviewSurface(path: path, requestID: requestID, title: CommandActionCopy.review.text(ru),
            closeTitle: L.t(.locClose), askTitle: CommandActionCopy.askReview.text(ru),
            isCurrent: { stillOwnsReview }, close: { isPresented = false },
            prepareDraft: { draft in
                guard stillOwnsReview else { return }
                appState.prepareCommandDraft(draft)
                isPresented = false
            },
            load: { directory in try Self.preview(directory) })
    }

    /// - Input: Active workspace.
    /// - Output: A bounded, redacted diff, or the latest change when clean.
    /// - What: Show tracked changes and names of untracked files without reading their bodies.
    /// - Dependencies: GitRepository, SecretRedactor.
    nonisolated static func preview(_ path: String) throws -> String {
        try readOnlyPreview(path, resolve: { try GitRepository.repositoryRoot(for: $0) },
            read: { arguments, root in try GitRepository.run(arguments, in: root) })
    }

    /// - Input: workspace, repository resolver and read-only command result reader.
    /// - Output: the existing bounded review display.
    /// - What: same fixed Git arguments; tests record these calls with synthetic strings.
    /// - Dependencies: SecretRedactor, explicit results rather than live Git in tests.
    nonisolated static func readOnlyPreview(_ path: String, resolve: (String) throws -> String,
                                            read: ([String], String) throws -> String) throws -> String {
        let root = try resolve(path)
        let readOnly = ["--no-optional-locks"]
        let status = try read(readOnly + ["status", "--porcelain", "--untracked-files=normal"], root)
        let flags = ["--no-ext-diff", "--no-textconv", "--no-color", "--"]
        let changes: String
        if status.isEmpty {
            changes = try read(readOnly + ["show", "--format=short"] + flags, root)
        } else {
            let staged = try read(readOnly + ["diff", "--cached"] + flags, root)
            let working = try read(readOnly + ["diff"] + flags, root)
            changes = [status, staged, working].joined(separator: "\n\n")
        }
        let safe = SecretRedactor.redact(changes)
        return safe.count > 48_000 ? String(safe.prefix(48_000)) + "\n…" : safe
    }
}
