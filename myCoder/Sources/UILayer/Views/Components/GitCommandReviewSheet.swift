import SwiftUI
import MyCoderServices

/// A review never mutates the working tree, commits or pushes.
struct GitCommandReviewSheet: View {
    @EnvironmentObject private var appState: AppState
    let path: String
    @Binding var isPresented: Bool
    let isCurrent: @MainActor () -> Bool
    @State private var diff: String?
    @State private var failed = false
    private var ru: Bool { appState.appLanguage == .russian }
    private var stillOwnsReview: Bool {
        isCurrent() && WorkspaceSceneSelectionScope.sameBytes(path, appState.selectedWorkspace?.path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(CommandActionCopy.review.text(ru)).font(.headline)
            Text(verbatim: path).foregroundStyle(.secondary)
            ScrollView {
                if let diff {
                    Text(verbatim: diff).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                } else { ProgressView() }
            }
            HStack {
                Button(L.t(.locClose)) { isPresented = false }
                Spacer()
                Button(CommandActionCopy.askReview.text(ru)) {
                    guard !failed, let diff, stillOwnsReview else { return }
                    appState.prepareCommandDraft("Review the following Git changes. Identify regressions with file and line references. Do not edit or publish anything.\n\n" + diff)
                    isPresented = false
                }
                .disabled(failed || diff == nil || !stillOwnsReview)
            }
        }
        .padding(20)
        .frame(width: 650, height: 480)
        .task(id: path) {
            guard stillOwnsReview else { return }
            let directory = path
            do {
                let text = try await Task.detached(priority: .userInitiated) {
                    try Self.preview(directory)
                }.value
                guard !Task.isCancelled, stillOwnsReview else { return }
                diff = text
            } catch {
                guard !Task.isCancelled, stillOwnsReview else { return }
                failed = true
                diff = SecretRedactor.redact(error.localizedDescription)
            }
        }
    }

    /// - Input: Active workspace.
    /// - Output: A bounded, redacted diff, or the latest change when clean.
    /// - What: Show tracked changes and names of untracked files without reading their bodies.
    /// - Dependencies: GitRepository, SecretRedactor.
    nonisolated static func preview(_ path: String) throws -> String {
        let root = try GitRepository.repositoryRoot(for: path)
        let readOnly = ["--no-optional-locks"]
        let status = try GitRepository.run(readOnly + ["status", "--porcelain", "--untracked-files=normal"], in: root)
        let flags = ["--no-ext-diff", "--no-textconv", "--no-color", "--"]
        let changes: String
        if status.isEmpty {
            changes = try GitRepository.run(readOnly + ["show", "--format=short"] + flags, in: root)
        } else {
            let staged = try GitRepository.run(readOnly + ["diff", "--cached"] + flags, in: root)
            let working = try GitRepository.run(readOnly + ["diff"] + flags, in: root)
            changes = [status, staged, working].joined(separator: "\n\n")
        }
        let safe = SecretRedactor.redact(changes)
        return safe.count > 48_000 ? String(safe.prefix(48_000)) + "\n…" : safe
    }
}
