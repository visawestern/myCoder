/// Snapshot of the right-panel Git rows. It never opens a repository or
/// presents a previous snapshot when the selected folder has no repository.
package struct RightPanelGitPresentation: Sendable, Equatable {
    package let branch: String
    package let branches: [String]
    package let additions: Int
    package let deletions: Int
    package let files: [MimoVcsFileDiff]

    package var hasChanges: Bool {
        additions > 0 || deletions > 0 || !files.isEmpty
    }

    /// Existing reports carry neither an acquisition-source receipt nor a
    /// revision. Remote/fallback summary counts can be present without rows.
    /// This describes the displayed evidence, not actual project mutations.
    package enum EvidenceScope: Sendable, Equatable {
        case fileRows
        case totalsOnly
        case noRows

        package var notice: String? {
            switch self {
            case .fileRows: return nil
            case .totalsOnly: return "Summary totals only; no file rows"
            case .noRows: return "No file rows reported"
            }
        }
    }

    package var evidenceScope: EvidenceScope {
        if !files.isEmpty { return .fileRows }
        return hasChanges ? .totalsOnly : .noRows
    }

    package static let provenanceNotice =
        "Source and time not recorded here. Authorship, commit and publication are not verified."

    package init(branch: String, branches: [String], additions: Int, deletions: Int,
                 files: [MimoVcsFileDiff]) {
        self.branch = branch
        self.branches = branches
        self.additions = additions
        self.deletions = deletions
        self.files = files
    }

    /// - Input: whether the selected folder has a repository; a lazy snapshot of its rows.
    /// - Output: nil for the initialization UI, otherwise its branch and change details.
    /// - What: skips reading any cached repository data for a folder without Git.
    /// - Dependencies: RightPanelGitPresentation.
    package static func visible(
        isInitialized: Bool, read: () -> RightPanelGitPresentation
    ) -> RightPanelGitPresentation? {
        guard isInitialized else { return nil }
        return read()
    }
}
