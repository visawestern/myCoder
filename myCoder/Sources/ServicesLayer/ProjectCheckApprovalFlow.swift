import Foundation

/// Coordinates an already prepared local check, without resolving permission,
/// launching a process, or supplying a default executor of its own.
package enum ProjectCheckApprovalFlow {
    package enum Outcome: Equatable {
        case noRunner
        case invalidSelector
        case cancelled
        case completed(String)
    }

    /// - Input: the canonical directory and exact command list from the existing preparation.
    /// - Output: the same details the approval presenter displays to the user.
    /// - What: prevent approval copy from diverging from the actual proposed commands.
    /// - Dependencies: ProjectCommandChecks.
    package static func confirmationText(for checks: ProjectCommandChecks) -> String {
        ([checks.directory] + checks.commands).joined(separator: "\n\n")
    }

    /// - Input: existing preparation, live owner, explicit approval and injected run action.
    /// - Output: a check result or a reason no run was started.
    /// - What: re-check the caller's exact owner before and after confirmation and progress.
    /// - Dependencies: ProjectCommandChecks and the caller's existing admission checks.
    @MainActor
    package static func run(preparation: ProjectCommandChecks.Preparation,
                            ownerIsCurrent: @MainActor () -> Bool,
                            confirm: @MainActor (ProjectCommandChecks) async -> Bool,
                            progress: @MainActor (ProjectCommandChecks) -> Void,
                            execute: @MainActor (ProjectCommandChecks) async -> String?) async -> Outcome {
        let checks: ProjectCommandChecks
        switch preparation {
        case .noRunner: return .noRunner
        case .invalidSelector: return .invalidSelector
        case .ready(let ready): checks = ready
        }
        guard !Task.isCancelled, ownerIsCurrent() else { return .cancelled }
        guard await confirm(checks), !Task.isCancelled, ownerIsCurrent() else { return .cancelled }
        progress(checks)
        guard !Task.isCancelled, ownerIsCurrent() else { return .cancelled }
        guard let output = await execute(checks) else { return .cancelled }
        return .completed(output)
    }
}
