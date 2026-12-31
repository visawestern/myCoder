import AppKit
import Foundation
import MyCoderCore

/// The physical edge of the scroll/mouse API. The live dispatch still uses
/// the same native activation, coordinates, HID wheel and process mouse events.
/// A fixture records the actual scheduled events without invoking any of them.
@MainActor
package struct ChatScrollPhysicalInputDispatch: Sendable {
    let activate: @MainActor @Sendable () -> Void
    let warp: @MainActor @Sendable (CGPoint) -> Void
    let postWheel: @MainActor @Sendable (CGPoint, Int32) -> Void
    let postMouse: @MainActor @Sendable (CGPoint, CGEventType, CGMouseButton) -> Void
    let pause: @MainActor @Sendable (Int) async -> Void

    package init(
        activate: @escaping @MainActor @Sendable () -> Void,
        warp: @escaping @MainActor @Sendable (CGPoint) -> Void,
        postWheel: @escaping @MainActor @Sendable (CGPoint, Int32) -> Void,
        postMouse: @escaping @MainActor @Sendable (CGPoint, CGEventType, CGMouseButton) -> Void,
        pause: @escaping @MainActor @Sendable (Int) async -> Void
    ) {
        self.activate = activate
        self.warp = warp
        self.postWheel = postWheel
        self.postMouse = postMouse
        self.pause = pause
    }

    /// The production path is never returned to a test runner.
    fileprivate static var live: Self {
        Self(
            activate: {
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.mycoder.app").first {
                    app.activate(options: [.activateAllWindows])
                }
            },
            warp: { _ = CGWarpMouseCursorPosition($0) },
            postWheel: { point, signed in
                if let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                       wheelCount: 1, wheel1: signed, wheel2: 0, wheel3: 0) {
                    event.location = point
                    event.post(tap: .cghidEventTap)
                }
            },
            postMouse: { point, type, button in
                if let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                       mouseCursorPosition: point, mouseButton: button) {
                    event.postToPid(getpid())
                }
            },
            pause: { milliseconds in
                _ = try? await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000) // best-effort: cancellation only shortens the existing native event settling delay.
            }
        )
    }
}

/// The shared diagnostic bridge must not discover another test's window or
/// dispatch desktop input from the test runner. Explicit mounted fixtures
/// own exactly one window and an optional recording dispatcher in their task.
@MainActor
package enum ChatScrollWindowEffectScope {
    @MainActor
    private final class Fixture: Sendable {
        let window: NSWindow?
        let input: ChatScrollPhysicalInputDispatch?
        init(window: NSWindow?, input: ChatScrollPhysicalInputDispatch?) {
            self.window = window
            self.input = input
        }
    }

    @TaskLocal private static var fixture: Fixture? = nil

    /// - Input: an optional explicit mounted window and a non-global dispatch recorder.
    /// - Output: the fixture operation's result.
    /// - What: confines selection and input to this synchronous test scope.
    /// - Dependencies: task-local inheritance; no global setter.
    package static func withFixture<Result>(
        window: NSWindow?, input: ChatScrollPhysicalInputDispatch? = nil,
        _ operation: @MainActor () throws -> Result
    ) rethrows -> Result {
        try $fixture.withValue(Fixture(window: window, input: input), operation: operation)
    }

    /// - Input: explicitly mounted window, optional recording dispatcher and async operation.
    /// - Output: the operation's result or its thrown error.
    /// - What: keeps the same fixture identity across awaits in the API handler.
    /// - Dependencies: task-local inheritance and the main actor.
    package static func withFixtureAsync<Result: Sendable>(
        window: NSWindow?, input: ChatScrollPhysicalInputDispatch? = nil,
        _ operation: @MainActor () async throws -> Result
    ) async rethrows -> Result {
        try await $fixture.withValue(Fixture(window: window, input: input), operation: operation)
    }

    /// - Input: active task-local window scope, or the ordinary application environment.
    /// - Output: exact mounted window, normal production selection, or nil.
    /// - What: never falls back to another window in a fixture or a test runner.
    /// - Dependencies: AppWindowEffectScope, TestRunDetector, NSApplication.
    static func resolveWindow() -> NSWindow? {
        guard AppWindowEffectScope.allowsLiveWindows else { return nil }
        // An explicit fixture is restrictive even if a runner was launched
        // without its normal test-mode marker. Never fall through to ambient.
        if let fixture { return fixture.window }
        guard !TestRunDetector.isRunningTests, let app = NSApp else { return nil }
        return app.keyWindow ?? app.mainWindow ?? app.windows.first(where: { $0.isVisible })
    }

    /// - Input: the exact window containing the selected scroll view.
    /// - Output: the matching fixture dispatcher, live production dispatcher, or nil.
    /// - What: rejects ambient or mismatched fixture input before OS effects.
    /// - Dependencies: AppWindowEffectScope, TestRunDetector, task-local identity.
    static func input(for window: NSWindow) -> ChatScrollPhysicalInputDispatch? {
        guard AppWindowEffectScope.allowsLiveWindows else { return nil }
        if let fixture {
            guard fixture.window === window else { return nil }
            return fixture.input
        }
        guard !TestRunDetector.isRunningTests else { return nil }
        return .live
    }

    /// Prevent an explicitly scoped fixture from logging to the real app home
    /// even when a caller omitted the usual test-mode environment.
    static var hasFixture: Bool { fixture != nil }
}
