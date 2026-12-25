import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderUI

fileprivate enum PanelVisibilityControl: Hashable {
    case projects
    case console
    case consoleWithoutChat
    case generationIndicator
    case terminal
    case closeConsole
    case closeTerminal
}

@MainActor
fileprivate final class PanelVisibilityReceipt {
    weak var owner: WorkspacePanelVisibilityPresentation?
    weak var marker: NSTextField?
    var sceneID: UUID?
    var actions: [PanelVisibilityControl: PrimitiveButtonStyleConfiguration] = [:]

    func trigger(_ control: PanelVisibilityControl) throws {
        let action = try #require(actions[control])
        action.trigger()
    }
}

@MainActor
fileprivate struct PanelVisibilityFixtureStyle: PrimitiveButtonStyle {
    let control: PanelVisibilityControl
    let receipt: PanelVisibilityReceipt

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { receipt.actions[control] = configuration }
    }
}

@MainActor
fileprivate struct PanelVisibilityMarker: NSViewRepresentable {
    let value: String
    let receipt: PanelVisibilityReceipt

    func makeNSView(context: Context) -> NSTextField {
        let label = NSTextField(labelWithString: value)
        receipt.marker = label
        return label
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        nsView.stringValue = value
    }
}

@MainActor
fileprivate struct PanelVisibilitySceneSurface: View {
    @Environment(WorkspacePanelVisibilityPresentation.self) private var panel
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    let receipt: PanelVisibilityReceipt

    var body: some View {
        VStack {
            PanelVisibilityMarker(value: "projects:\(panel.showGoal) console:\(panel.consoleVisible) terminal:\(panel.showTerminal)",
                                  receipt: receipt)
            control("Projects", .projects) { panel.showGoal.toggle() }
            control("Console", .console) { panel.activateConsole(.toolbar(hasSelectedChat: true)) }
            control("No selected chat", .consoleWithoutChat) { panel.activateConsole(.toolbar(hasSelectedChat: false)) }
            control("Generation indicator", .generationIndicator) { panel.activateConsole(.generationIndicator) }
            control("Terminal", .terminal) { panel.showTerminal.toggle() }
            control("Close console", .closeConsole) { panel.consoleVisible = false }
            control("Close terminal", .closeTerminal) { panel.showTerminal = false }
        }
        .onAppear {
            receipt.owner = panel
            receipt.sceneID = sceneID
        }
    }

    private func control(_ title: String, _ action: PanelVisibilityControl,
                         perform: @escaping () -> Void) -> some View {
        Button(title, action: perform)
            .buttonStyle(PanelVisibilityFixtureStyle(control: action, receipt: receipt))
    }
}

fileprivate final class PanelVisibilitySceneWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Two real mounted passive workspace scope components. Their presentation
/// controls exercise the same transitions as ordinary UI; the primary backing
/// is an explicit in-memory fixture, not AppState, DB settings or a user profile.
@MainActor
@Suite("Mounted workspace panel visibility", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                      && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeWorkspacePanelVisibilityTests {
    @Test("Two mounted scenes switch and close panels independently; primary API backing is unchanged")
    func independentMountedPanels() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let backing = WorkspacePanelVisibilityPresentation(ownerID: UUID(), initiallyShowingProjects: true)
        let registry = WorkspacePanelPresentationRegistry()
        let receiptA = PanelVisibilityReceipt()
        let receiptB = PanelVisibilityReceipt()
        let first = mount(PanelVisibilitySceneSurface(receipt: receiptA)
            .modifier(WorkspaceSidebarSceneScope(panelRegistry: registry, panelBacking: backing)), offset: 0)
        defer { close(first) }
        try await wait([first]) {
            receiptA.owner != nil && receiptA.actions.count == 7 && receiptA.marker?.window === first
        }
        let a = try #require(receiptA.owner)
        let second = mount(PanelVisibilitySceneSurface(receipt: receiptB)
            .modifier(WorkspaceSidebarSceneScope(panelRegistry: registry, panelBacking: backing)), offset: 440)
        defer { close(second) }
        try await wait([first, second]) {
            receiptB.owner != nil && receiptB.actions.count == 7 && receiptB.marker?.window === second
        }
        let b = try #require(receiptB.owner)
        #expect(a !== b && a.ownerID != b.ownerID)
        #expect(a.ownerID == receiptA.sceneID && b.ownerID == receiptB.sceneID)
        #expect(a.isPrimaryBacked && !b.isPrimaryBacked)
        try await wait([first, second]) {
            shows(receiptA, projects: true, console: false, terminal: false)
                && shows(receiptB, projects: true, console: false, terminal: false)
        }

        try receiptB.trigger(.console)
        try await wait([first, second]) {
            shows(receiptA, projects: true, console: false, terminal: false)
                && shows(receiptB, projects: false, console: true, terminal: false)
        }
        #expect(backing.showGoal && !backing.consoleVisible && !backing.showTerminal)
        try receiptB.trigger(.consoleWithoutChat)
        #expect(b.consoleVisible)
        try receiptB.trigger(.generationIndicator)
        try receiptB.trigger(.generationIndicator)
        #expect(b.consoleVisible && !b.showGoal)
        try receiptB.trigger(.terminal)
        try await wait([first, second]) {
            shows(receiptA, projects: true, console: false, terminal: false)
                && shows(receiptB, projects: false, console: true, terminal: true)
        }

        try receiptB.trigger(.projects)
        try await wait([first, second]) {
            shows(receiptB, projects: true, console: false, terminal: true)
        }

        // Existing process/API writers still affect the exact original primary
        // backing, not the independently mounted secondary presentation.
        backing.showTerminal = true
        backing.consoleVisible = true
        try await wait([first, second]) {
            shows(receiptA, projects: false, console: true, terminal: true)
                && shows(receiptB, projects: true, console: false, terminal: true)
        }
        try receiptA.trigger(.closeConsole)
        try receiptA.trigger(.closeTerminal)
        try await wait([first, second]) {
            shows(receiptA, projects: false, console: false, terminal: false)
                && shows(receiptB, projects: true, console: false, terminal: true)
        }
        #expect(!backing.consoleVisible && !backing.showTerminal && !backing.showGoal)
        try receiptA.trigger(.projects)
        #expect(backing.showGoal)

        close(first)
        try await wait([second]) { receiptB.owner === b && receiptB.marker?.window === second }
        backing.consoleVisible = true
        #expect(!b.consoleVisible && b.showGoal && b.showTerminal)
        try receiptB.trigger(.closeTerminal)
        try await wait([second]) { shows(receiptB, projects: true, console: false, terminal: false) }
        #expect(backing.consoleVisible && !backing.showTerminal)
    }

    @Test("A departing primary never promotes a retained secondary; direct mounts retain the old backing")
    func registryAndFallback() throws {
        let backing = WorkspacePanelVisibilityPresentation(ownerID: UUID(), initiallyShowingProjects: true)
        let registry = WorkspacePanelPresentationRegistry()
        var primary: WorkspacePanelVisibilityPresentation? = registry.makeOwner(ownerID: UUID(), primaryBacking: backing)
        let secondary = registry.makeOwner(ownerID: UUID(), primaryBacking: backing)
        #expect(primary?.isPrimaryBacked == true && !secondary.isPrimaryBacked)
        secondary.consoleVisible = true
        secondary.showTerminal = true
        primary = nil
        let newScene = registry.makeOwner(ownerID: UUID(), primaryBacking: backing)
        #expect(newScene.isPrimaryBacked && !secondary.isPrimaryBacked)
        #expect(secondary.consoleVisible && secondary.showTerminal && !secondary.showGoal)
        #expect(newScene.showGoal && !newScene.consoleVisible && !newScene.showTerminal)
        let direct = WorkspacePanelVisibilityPresentation.resolved(nil, fallback: backing)
        #expect(ObjectIdentifier(direct) == ObjectIdentifier(backing))
        direct.showGoal = false
        #expect(!backing.showGoal && !newScene.showGoal)
        #expect(secondary.consoleVisible && secondary.showTerminal)
        let explicit = WorkspacePanelVisibilityPresentation.resolved(secondary, fallback: backing)
        #expect(ObjectIdentifier(explicit) == ObjectIdentifier(secondary))
    }

    private func shows(_ receipt: PanelVisibilityReceipt, projects: Bool, console: Bool, terminal: Bool) -> Bool {
        receipt.marker?.stringValue == "projects:\(projects) console:\(console) terminal:\(terminal)"
    }

    private func mount<V: View>(_ content: V, offset: CGFloat) -> NSWindow {
        let frame = NSRect(x: -20_000 - offset, y: -20_000, width: 400, height: 280)
        let window = PanelVisibilitySceneWindow(contentRect: frame, styleMask: [.borderless],
                                                backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func wait(_ windows: [NSWindow], until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            for window in windows {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }
}
