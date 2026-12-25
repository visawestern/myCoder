import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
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

@MainActor
@Observable
fileprivate final class PassiveSettingsSelectionFixture {
    var range = 30
    var theme: AppTheme? = nil
    var positivePressed = false
    @ObservationIgnored var actions: [String: PrimitiveButtonStyleConfiguration] = [:]
    @ObservationIgnored var selected: [String: Bool] = [:]

    func capture(_ id: String) -> PassiveSettingsSelectionCapture {
        { [self] configuration, flag in
            actions[id] = configuration
            selected[id] = flag
        }
    }
}

@MainActor
fileprivate struct PassiveSettingsSelectionSurface: View {
    @Bindable var fixture: PassiveSettingsSelectionFixture
    private let appearance = PassiveRenderAppearance(theme: .paper, language: .english)

    var body: some View {
        VStack {
            Button("Positive control") { fixture.positivePressed = true }
                .buttonStyle(PassiveSettingsSelectionCaptureStyle(selected: false, capture: fixture.capture("positive")))
            HStack {
                SettingsSegmentButton(title: appearance.text(.locLast7Days), isSelected: fixture.range == 7,
                                      appearance: appearance, captureSelection: fixture.capture("7")) {
                    fixture.range = 7
                }
                SettingsSegmentButton(title: appearance.text(.locLast30Days), isSelected: fixture.range == 30,
                                      appearance: appearance, captureSelection: fixture.capture("30")) {
                    fixture.range = 30
                }
            }
            SettingsThemeOptionButton(title: appearance.text(.settingsAppThemeAuto), isSelected: fixture.theme == nil,
                                      appearance: appearance, captureSelection: fixture.capture("auto")) {
                fixture.theme = nil
            }
            SettingsThemeOptionButton(title: AppTheme.paper.rawValue, isSelected: fixture.theme == .paper,
                                      appearance: appearance, captureSelection: fixture.capture("paper")) {
                fixture.theme = .paper
            }
        }
        .environment(\.interfaceFontScale, 1)
        .environment(\.colorScheme, .light)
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

    @Test("Mounted usage and theme rows trigger their own actions and update the selected presentation")
    func settingsSelectionActions() async throws {
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = PassiveSettingsSelectionFixture()
        let frame = NSRect(x: -20_000, y: -20_000, width: 340, height: 240)
        let host = NSHostingView(rootView: PassiveSettingsSelectionSurface(fixture: fixture))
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
            fixture.actions.removeAll()
        }

        try await waitSelectionLayout(host: host, window: window) {
            host.window === window && host.bounds.width > 0 && fixture.actions.count == 5
        }
        #expect(fixture.range == 30 && fixture.theme == nil && !fixture.positivePressed)
        #expect(fixture.selected == ["positive": false, "7": false, "30": true, "auto": true, "paper": false])
        let positive = try #require(fixture.actions["positive"])
        positive.trigger()
        try #require(fixture.positivePressed, "Positive real mounted button action must work")

        let seven = try #require(fixture.actions["7"])
        seven.trigger()
        try await waitSelectionLayout(host: host, window: window) {
            fixture.range == 7 && fixture.selected["7"] == true && fixture.selected["30"] == false
        }
        #expect(fixture.theme == nil && fixture.selected["auto"] == true)
        let paper = try #require(fixture.actions["paper"])
        paper.trigger()
        try await waitSelectionLayout(host: host, window: window) {
            fixture.theme == .paper && fixture.selected["paper"] == true && fixture.selected["auto"] == false
        }
        #expect(fixture.range == 7)
        let thirty = try #require(fixture.actions["30"])
        thirty.trigger()
        let auto = try #require(fixture.actions["auto"])
        auto.trigger()
        try await waitSelectionLayout(host: host, window: window) {
            fixture.range == 30 && fixture.theme == nil && fixture.selected["30"] == true
                && fixture.selected["7"] == false && fixture.selected["auto"] == true && fixture.selected["paper"] == false
        }
    }

    private func waitSelectionLayout(host: NSView, window: NSWindow,
                                     ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if ready() { return }
            try await Task.sleep(for: .milliseconds(16))
        } while ContinuousClock.now < deadline
        try #require(ready(), "The actual selection leaves must mount and propagate their local state")
    }
}
