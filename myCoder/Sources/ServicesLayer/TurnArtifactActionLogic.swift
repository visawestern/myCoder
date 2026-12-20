import Foundation

/// Point checks for already identified chat artifacts. No directory discovery or tool execution.
package enum TurnArtifactActionLogic {
    /// - Input: a recorded artifact and its project root.
    /// - Output: that file's URL, or nil if it no longer identifies a regular file.
    /// - What: use the same check at render and dispatch time.
    /// - Dependencies: `TurnArtifactsLogic.exists`, `TurnArtifactsLogic.url`.
    package static func availableURL(for artifact: TurnArtifact, projectRoot: String) -> URL? {
        guard TurnArtifactsLogic.exists(path: artifact.path, projectRoot: projectRoot) else { return nil }
        return TurnArtifactsLogic.url(for: artifact.path, projectRoot: projectRoot)
    }

    /// - Input: recorded artifact, its project root and an explicit UI action.
    /// - Output: no result; the action is called at most once with the existing file URL.
    /// - What: recheck after render; never dispatch a missing or non-file item.
    /// - Dependencies: `availableURL`.
    package static func perform(_ artifact: TurnArtifact, projectRoot: String, action: (URL) -> Void) {
        guard let url = availableURL(for: artifact, projectRoot: projectRoot) else { return }
        action(url)
    }

    /// - Input: source selected from the card and destination confirmed by the user.
    /// - Output: a copy at the destination, or no write for a stale source or same file URL.
    /// - What: revalidate the source after the save panel and write the copy atomically.
    /// - Dependencies: `TurnArtifactsLogic.isExistingFile`, `Data`.
    package static func saveCopy(from source: URL, to destination: URL) throws {
        guard source.isFileURL, destination.isFileURL,
              source.standardizedFileURL != destination.standardizedFileURL,
              TurnArtifactsLogic.isExistingFile(source.path) else { return }
        try Data(contentsOf: source).write(to: destination, options: .atomic)
    }
}
