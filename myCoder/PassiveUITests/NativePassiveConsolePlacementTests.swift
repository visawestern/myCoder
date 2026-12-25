import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderUI

@MainActor @Observable
fileprivate final class ConsolePlacementFixturePreferences {
    var saved: ConsolePlacement = .rightSidebar
    private(set) var writes = 0
    func save(_ value: ConsolePlacement) {
        saved = value
        writes += 1
    }
}

@MainActor
fileprivate final class ConsolePlacementFixtureReceipt {
    var owner: WorkspaceConsolePlacementPresentation?
    var moveAction: PrimitiveButtonStyleConfiguration?
    weak var right: NSTextField?
    weak var bottom: NSTextField?

    func matches(_ placement: ConsolePlacement, chat: String, in window: NSWindow) -> Bool {
        let mountedRight = right?.window === window
        let mountedBottom = bottom?.window === window
        switch placement {
        case .rightSidebar: return mountedRight && !mountedBottom && right?.stringValue == chat
        case .bottomPanel: return mountedBottom && !mountedRight && bottom?.stringValue == chat
        }
    }
}

fileprivate struct ConsolePlacementFixtureCapture: PrimitiveButtonStyle {
    let receipt: ConsolePlacementFixtureReceipt
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { receipt.moveAction = configuration }
    }
}

fileprivate struct ConsolePlacementFixtureMarker: NSViewRepresentable {
    let placement: ConsolePlacement
    let chat: String
    let receipt: ConsolePlacementFixtureReceipt
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(labelWithString: chat)
        updateNSView(field, context: context)
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        field.stringValue = chat
        switch placement {
        case .rightSidebar: receipt.right = field
        case .bottomPanel: receipt.bottom = field
        }
    }
}

fileprivate struct ConsolePlacementFixtureSurface: View {
    @Environment(WorkspaceConsolePlacementPresentation.self) private var owner
    let preferences: ConsolePlacementFixturePreferences
    let chat: String
    let receipt: ConsolePlacementFixtureReceipt

    var body: some View {
        VStack {
            Button("Move fixture console") { owner.move(persisted: preferences.saved, save: preferences.save) }
                .buttonStyle(ConsolePlacementFixtureCapture(receipt: receipt))
            if let id = owner.sessionID(at: .rightSidebar, visible: true,
                                        persisted: preferences.saved, selected: chat) {
                ConsolePlacementFixtureMarker(placement: .rightSidebar, chat: id, receipt: receipt)
                    .frame(width: 200, height: 20)
            }
            if let id = owner.sessionID(at: .bottomPanel, visible: true,
                                        persisted: preferences.saved, selected: chat) {
                ConsolePlacementFixtureMarker(placement: .bottomPanel, chat: id, receipt: receipt)
                    .frame(width: 200, height: 20)
            }
        }
        .onAppear {
            receipt.owner = owner
            owner.seed(preferences.saved)
        }
    }
}

fileprivate final class ConsolePlacementFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The actual mounted scene presentation and slot-admission code, with an
/// in-memory stand-in for the existing saved preference. No AppState, console
/// data, active chat, command, settings file, or user profile is used.
@MainActor
@Suite("Passive mounted console placement", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                      && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveConsolePlacementTests {
    @Test("Moving one mounted console neither moves its peer nor changes the shared visibility contract")
    func localPlacementAndNewWindowSeed() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let prefs = ConsolePlacementFixturePreferences()
        let a = ConsolePlacementFixtureReceipt(), b = ConsolePlacementFixtureReceipt()
        let first = mount(ConsolePlacementFixtureSurface(preferences: prefs, chat: "fixture-A", receipt: a)
            .modifier(WorkspaceSidebarSceneScope()), offset: 0)
        let second = mount(ConsolePlacementFixtureSurface(preferences: prefs, chat: "fixture-B", receipt: b)
            .modifier(WorkspaceSidebarSceneScope()), offset: 440)
        defer { close(first); close(second) }
        try await wait([first, second]) {
            a.matches(.rightSidebar, chat: "fixture-A", in: first)
                && b.matches(.rightSidebar, chat: "fixture-B", in: second)
                && a.moveAction != nil && b.moveAction != nil
        }
        let ownerA = try #require(a.owner)
        let ownerB = try #require(b.owner)
        #expect(ownerA !== ownerB && prefs.writes == 0)
        let moveA = try #require(a.moveAction)
        moveA.trigger()
        try await wait([first, second]) {
            a.matches(.bottomPanel, chat: "fixture-A", in: first)
                && b.matches(.rightSidebar, chat: "fixture-B", in: second)
        }
        #expect(prefs.saved == .bottomPanel && prefs.writes == 1)
        #expect(ownerB.resolved(persisted: prefs.saved) == .rightSidebar)

        let c = ConsolePlacementFixtureReceipt()
        let third = mount(ConsolePlacementFixtureSurface(preferences: prefs, chat: "fixture-C", receipt: c)
            .modifier(WorkspaceSidebarSceneScope()), offset: 880)
        defer { close(third) }
        try await wait([first, second, third]) {
            a.matches(.bottomPanel, chat: "fixture-A", in: first)
                && b.matches(.rightSidebar, chat: "fixture-B", in: second)
                && c.matches(.bottomPanel, chat: "fixture-C", in: third)
        }
        #expect(prefs.writes == 1)
        let currentB = try #require(b.moveAction)
        currentB.trigger()
        try await wait([first, second, third]) {
            a.matches(.bottomPanel, chat: "fixture-A", in: first)
                && b.matches(.bottomPanel, chat: "fixture-B", in: second)
                && c.matches(.bottomPanel, chat: "fixture-C", in: third)
        }
        let movedB = try #require(b.moveAction)
        movedB.trigger()
        try await wait([first, second, third]) {
            a.matches(.bottomPanel, chat: "fixture-A", in: first)
                && b.matches(.rightSidebar, chat: "fixture-B", in: second)
                && c.matches(.bottomPanel, chat: "fixture-C", in: third)
        }
        #expect(prefs.saved == .rightSidebar && prefs.writes == 3)
        close(first)
        try await wait([second, third]) {
            b.matches(.rightSidebar, chat: "fixture-B", in: second)
                && c.matches(.bottomPanel, chat: "fixture-C", in: third)
        }
        #expect(b.owner === ownerB)
    }

    @Test("Hidden and inactive slots never evaluate active selection; seeded peers never read persistence")
    func lazySlotSelection() {
        let owner = WorkspaceConsolePlacementPresentation()
        owner.seed(.bottomPanel)
        var selectionReads = 0
        var savedReads = 0
        func saved() -> ConsolePlacement { savedReads += 1; return .rightSidebar }
        func selected() -> String? { selectionReads += 1; return "fixture" }
        let hidden = owner.sessionID(at: .bottomPanel, visible: false, persisted: saved(), selected: selected())
        let wrong = owner.sessionID(at: .rightSidebar, visible: true, persisted: saved(), selected: selected())
        #expect(hidden == nil && wrong == nil)
        #expect(selectionReads == 0 && savedReads == 0)
        let visible = owner.sessionID(at: .bottomPanel, visible: true, persisted: saved(), selected: selected())
        #expect(visible == "fixture" && selectionReads == 1 && savedReads == 0)
        owner.seed(.rightSidebar)
        let reseeded = owner.resolved(persisted: saved())
        #expect(reseeded == .bottomPanel && savedReads == 0)
    }

    private func mount<V: View>(_ content: V, offset: CGFloat) -> NSWindow {
        let frame = NSRect(x: -20_000 - offset, y: -20_000, width: 400, height: 280)
        let window = ConsolePlacementFixtureWindow(contentRect: frame, styleMask: [.borderless],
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
