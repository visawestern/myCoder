import Foundation

extension BackgroundCommandCenter {
    /// - Input: assessed local build/test command and exact original project authority.
    /// - Output: a process ID, or nil when its one-shot live permission retired.
    /// - What: rechecks the admitted routine immediately before the actor starts the process.
    /// - Dependencies: ProjectSearchScope, OrchestratorToolRisk, start.
    func startAssessedProjectCommand(_ command: String, workingDirectory: String, sessionID: String?,
                                     scope: ProjectContinuationEvidence.ProjectSearchScope,
                                     current: @escaping @MainActor @Sendable () -> Bool) async -> String? {
        guard !Task.isCancelled, await current(), !Task.isCancelled,
              scope.matches(sessionID: sessionID, workingDirectory: workingDirectory),
              OrchestratorToolRisk.isRoutineLocalCommand(command) else { return nil }
        return start(command: command, workingDirectory: workingDirectory, sessionID: sessionID)
    }
}
