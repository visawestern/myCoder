/// Lets a headless fixture decline live windows without changing process
/// globals or the AppKit windows that a sibling test owns.
@MainActor
package enum AppWindowEffectScope {
    @TaskLocal private static var suppressesLiveWindows = false

    package static var allowsLiveWindows: Bool { !suppressesLiveWindows }

    /// - Input: one headless fixture operation.
    /// - Output: its result or thrown error.
    /// - What: narrows only this fixture task, without injecting a window or capture provider.
    /// - Dependencies: task-local inheritance.
    package static func withoutLiveWindows<Result: Sendable>(
        _ operation: @MainActor () async throws -> Result
    ) async rethrows -> Result {
        try await $suppressesLiveWindows.withValue(true, operation: operation)
    }
}
