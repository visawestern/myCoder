import AppKit
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

/// Exercises the actual numerical row on a private ordinary Binding<Int>.
/// Both actions use the mounted Button's public configuration, and the
/// fixture observes SwiftUI's own enabled environment. No application state,
/// account, accessibility action, system input, or persisted setting is used.
@MainActor
@Suite("Mounted passive numeric settings row", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_STANDALONE_PASSIVE_UI"] == "1"))
struct NativePassiveNumberRowTests {
    private static let appearance = PassiveRenderAppearance(theme: .paper, language: .english)

    @MainActor @Observable
    fileprivate final class Fixture {
        struct StepReceipt {
            let configuration: PrimitiveButtonStyleConfiguration
            let enabled: Bool
        }

        var number = 4
        @ObservationIgnored var writes: [Int] = []
        @ObservationIgnored var captures: [SettingsNumberLogic.Control: StepReceipt] = [:]
        @ObservationIgnored var mounts = 0
        @ObservationIgnored var rowSize: CGSize = .zero

        var numberBinding: Binding<Int> {
            Binding(
                get: { self.number },
                set: { value in
                    self.writes.append(value)
                    self.number = value
                }
            )
        }
    }

    private struct Sample: View {
        let fixture: Fixture

        var body: some View {
            SettingsNumberRow(
                title: "Fixture ordinary number", value: fixture.numberBinding, range: 3...5,
                appearance: appearance, captureStepConfiguration: { control, configuration, enabled in
                    fixture.captures[control] = Fixture.StepReceipt(configuration: configuration, enabled: enabled)
                }
            )
            .onAppear { fixture.mounts += 1 }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { fixture.rowSize = $0 }
            .padding(12)
            .environment(\.interfaceFontScale, 1)
        }
    }

    @Test("The actual plus and minus actions update only the mounted fixture binding and report bounds")
    func mountedNumericStepActions() async throws {
        let fixture = Fixture()
        let mount = Mount(Sample(fixture: fixture))
        defer {
            mount.close()
            fixture.captures.removeAll()
        }
        try await wait(fixture, in: mount, value: 4, plusEnabled: true, minusEnabled: true)
        let mounted = fixture.mounts
        try #require(mounted > 0 && fixture.writes.isEmpty)

        // Each action comes from an enabled, currently mounted control.
        // Disabled controls are observed, never programmatically invoked.
        try trigger(.increment, in: fixture)
        try await wait(fixture, in: mount, value: 5, plusEnabled: false, minusEnabled: true)
        #expect(fixture.writes == [5])
        #expect(fixture.mounts == mounted)

        try trigger(.decrement, in: fixture)
        try await wait(fixture, in: mount, value: 4, plusEnabled: true, minusEnabled: true)
        #expect(fixture.writes == [5, 4])

        try trigger(.decrement, in: fixture)
        try await wait(fixture, in: mount, value: 3, plusEnabled: true, minusEnabled: false)
        #expect(fixture.writes == [5, 4, 3])

        try trigger(.increment, in: fixture)
        try await wait(fixture, in: mount, value: 4, plusEnabled: true, minusEnabled: true)
        #expect(fixture.writes == [5, 4, 3, 4])
        #expect(fixture.mounts == mounted)
    }

    private func trigger(_ control: SettingsNumberLogic.Control, in fixture: Fixture) throws {
        let receipt = try #require(fixture.captures[control])
        try #require(receipt.enabled, "Do not invoke a disabled primitive button")
        receipt.configuration.trigger()
    }

    private func wait(_ fixture: Fixture, in mount: Mount, value: Int,
                      plusEnabled: Bool, minusEnabled: Bool) async throws {
        func ready() -> Bool {
            mount.host.window === mount.window && fixture.mounts > 0
                && fixture.rowSize.width > 200 && fixture.rowSize.height > 15
                && fixture.number == value && fixture.captures.count == 2
                && fixture.captures[.increment]?.enabled == plusEnabled
                && fixture.captures[.decrement]?.enabled == minusEnabled
        }
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if ready() { return }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        let diagnostics = "Expected value \(value), plus \(plusEnabled), minus \(minusEnabled); "
            + "actual value \(fixture.number), writes \(fixture.writes), mounts \(fixture.mounts), row \(fixture.rowSize), "
            + "plus \(String(describing: fixture.captures[.increment]?.enabled)), "
            + "minus \(String(describing: fixture.captures[.decrement]?.enabled))"
        try #require(ready(), Comment(rawValue: diagnostics))
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V) {
            _ = NSApplication.shared
            let frame = NSRect(x: -20_000, y: -20_000, width: 400, height: 120)
            host = NSHostingView(rootView: root)
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
