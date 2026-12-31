import AppKit
import Testing
import MyCoderServices

@MainActor
enum ChatScrollWindowTestFixture {
    private final class Window: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    static func make(width: CGFloat = 500, height: CGFloat = 700) -> NSWindow {
        _ = NSApplication.shared
        let frame = NSRect(x: -20_000, y: -20_000, width: width, height: height)
        let window = Window(contentRect: frame, styleMask: [.borderless],
                            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.setFrameOrigin(frame.origin)
        expectUnordered(window)
        return window
    }

    static func expectUnordered(_ window: NSWindow) {
        #expect(!window.isVisible && !window.isKeyWindow && !window.isMainWindow)
        #expect(!NSScreen.screens.contains { $0.frame.intersects(window.frame) })
    }

    static func close(_ window: NSWindow) {
        expectUnordered(window)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }
}

/// Captures the actual asynchronous sequence, never calls AppKit activation,
/// Quartz cursor warp or posting. Retains exact point, signed value and delay.
@MainActor
final class RecordedScrollPhysicalInput {
    struct Wheel: Equatable { let point: CGPoint; let signed: Int32 }
    struct Mouse: Equatable { let point: CGPoint; let type: CGEventType; let button: CGMouseButton }

    private(set) var activations = 0
    private(set) var warps: [CGPoint] = []
    private(set) var wheels: [Wheel] = []
    private(set) var mouse: [Mouse] = []
    private(set) var pauses: [Int] = []

    var dispatch: ChatScrollPhysicalInputDispatch {
        ChatScrollPhysicalInputDispatch(
            activate: { self.activations += 1 },
            warp: { self.warps.append($0) },
            postWheel: { self.wheels.append(Wheel(point: $0, signed: $1)) },
            postMouse: { self.mouse.append(Mouse(point: $0, type: $1, button: $2)) },
            pause: { self.pauses.append($0) }
        )
    }

    func waitForPauses(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while pauses.count < count && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(pauses.count == count, "The actual dispatch must complete its requested sequence")
    }
}
