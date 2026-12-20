/// Animation lifecycle for the console cursor, independent of the list and SwiftUI.
package enum ChatConsoleCursorLogic {
    /// - Input: Reduce Motion preference, cancellable wait and a visibility sink.
    /// - Output: visible initially; alternating frames only while this task is active.
    /// - What: never commits a delayed frame after cancellation, even if the wait returns normally.
    /// - Dependencies: Task cancellation and the injected clock.
    @MainActor
    package static func run(reduceMotion: Bool,
                            wait: @MainActor () async throws -> Void = {
                                try await Task.sleep(for: .milliseconds(600))
                            },
                            show: @MainActor (Bool) -> Void) async {
        guard !Task.isCancelled else { return }
        var visible = true
        show(visible)
        guard !reduceMotion else { return }
        while !Task.isCancelled {
            do {
                try await wait()
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            visible.toggle()
            show(visible)
        }
    }
}
