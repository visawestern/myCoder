import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
@testable import MyCoderUI

@MainActor
@Observable
fileprivate final class PassiveVuexySwitchBindingFixture {
    var enabled = false
    @ObservationIgnored var control: PrimitiveButtonStyleConfiguration?
}

@MainActor
fileprivate struct PassiveVuexySwitchBindingSurface: View {
    @Bindable var fixture: PassiveVuexySwitchBindingFixture

    var body: some View {
        Toggle("Synthetic option", isOn: $fixture.enabled)
            .labelsHidden()
            .toggleStyle(VuexySwitchStyle(onColor: .green, offColor: .gray,
                                           width: 20, height: 12, labelSpacing: 0,
                                           capturePress: { fixture.control = $0 }))
            .frame(width: 22, height: 18)
    }
}

fileprivate final class PassiveVuexySwitchBindingWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Separate from accessibility observation: this checks the real visual button's
/// action with a local binding, not speech, labels or system accessibility.
@MainActor
@Suite("Passive Vuexy switch visual binding", .serialized,
       .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveVuexySwitchBindingTests {
    @Test("Actual mounted switch button follows the current binding in both directions")
    func switchAction() async throws {
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = PassiveVuexySwitchBindingFixture()
        let frame = NSRect(x: -20_000, y: -20_000, width: 120, height: 80)
        let host = NSHostingView(rootView: PassiveVuexySwitchBindingSurface(fixture: fixture))
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = PassiveVuexySwitchBindingWindow(contentRect: frame, styleMask: [.borderless],
                                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while fixture.control == nil, ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
        }
        let control = try #require(fixture.control, "Actual production switch visual button must mount")
        #expect(!fixture.enabled, "Mounting is not a user action")
        control.trigger()
        #expect(fixture.enabled)
        control.trigger()
        #expect(!fixture.enabled)
        fixture.enabled = true
        control.trigger()
        #expect(!fixture.enabled, "Action must read the current binding, not an old snapshot")
    }
}
