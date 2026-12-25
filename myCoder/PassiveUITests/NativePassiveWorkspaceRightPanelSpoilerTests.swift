import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderUI

/// The actual mounted passive scene modifier and the exact right-panel binding
/// use only memory owned by each scene. No full RightPanelView, AppState,
/// git refresh, provider, actual profile or UserDefaults suite participates.
@MainActor
@Suite("Passive workspace right-panel scene spoilers", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"))
struct NativePassiveWorkspaceRightPanelSpoilerTests {
    @Test("Mounted right-panel collapse choices remain local on refresh, hide/reopen and chat change")
    func independentMountedSpoilers() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let a = State(), b = State(), c = State()
        let ra = Receipt(), rb = Receipt(), rc = Receipt()
        let first = mount(SceneProbe(state: a, receipt: ra)
            .modifier(WorkspaceSidebarSceneScope()), index: 0)
        let second = mount(SceneProbe(state: b, receipt: rb)
            .modifier(WorkspaceSidebarSceneScope()), index: 1)
        defer { close(first); close(second) }
        try await wait([first, second]) {
            ra.matches([.chromecast], in: first) && rb.matches([.chromecast], in: second)
        }
        let firstOwner = try #require(ra.owner)
        let secondOwner = try #require(rb.owner)
        #expect(firstOwner !== secondOwner)
        let firstBinding = try #require(ra.binding)
        firstBinding.toggle(.git)
        b.pulse += 1 // force a different mounted body to read its state again
        try await wait([first, second]) {
            ra.matches([.chromecast, .git], in: first) && rb.matches([.chromecast], in: second)
        }
        let secondBinding = try #require(rb.binding)
        secondBinding.toggle(.goal)
        a.pulse += 1
        try await wait([first, second]) {
            ra.matches([.chromecast, .git], in: first) && rb.matches([.chromecast, .goal], in: second)
        }

        // Closing the right panel itself does not destroy its window owner.
        a.visible = false
        try await wait([first, second]) { ra.didUnmount && rb.matches([.chromecast, .goal], in: second) }
        let currentB = try #require(rb.binding)
        currentB.toggle(.terminal)
        try await wait([second]) { rb.matches([.chromecast, .goal, .terminal], in: second) }
        a.visible = true
        try await wait([first, second]) {
            ra.matches([.chromecast, .git], in: first) && rb.matches([.chromecast, .goal, .terminal], in: second)
        }
        #expect(ra.owner === firstOwner)

        a.chatID = "other-chat"
        try await wait([first]) { ra.chatID == "other-chat" && ra.matches([.chromecast], in: first) }
        let other = try #require(ra.binding)
        other.toggle(.plan)
        try await wait([first]) { ra.matches([.chromecast, .plan], in: first) }
        a.chatID = "shared-chat"
        try await wait([first, second]) {
            ra.chatID == "shared-chat" && ra.matches([.chromecast, .git], in: first)
                && rb.matches([.chromecast, .goal, .terminal], in: second)
        }

        // A newly mounted scene starts with defaults, without inheriting
        // either existing scene's changed layout.
        let third = mount(SceneProbe(state: c, receipt: rc)
            .modifier(WorkspaceSidebarSceneScope()), index: 2)
        defer { close(third) }
        try await wait([first, second, third]) {
            ra.matches([.chromecast, .git], in: first)
                && rb.matches([.chromecast, .goal, .terminal], in: second)
                && rc.matches([.chromecast], in: third)
        }
        #expect(rc.owner !== firstOwner && rc.owner !== secondOwner)
        close(first)
        b.pulse += 1
        try await wait([second, third]) {
            rb.matches([.chromecast, .goal, .terminal], in: second)
                && rc.matches([.chromecast], in: third)
        }
        #expect(rb.owner === secondOwner)
    }

    @Test("Different byte identities and anonymous chat have separate collapse state")
    func exactChatIdentity() {
        let owner = WorkspaceRightPanelSpoilerPresentation()
        owner.toggle(.git, in: "é")
        owner.toggle(.goal, in: nil)
        #expect(owner.collapsed(in: "é") == [.chromecast, .git])
        #expect(owner.collapsed(in: "e\u{301}") == [.chromecast])
        #expect(owner.collapsed(in: nil) == [.chromecast, .goal])
        #expect(owner.collapsed(in: "") == [.chromecast])
        owner.toggle(.git, in: "é")
        #expect(owner.collapsed(in: "é") == [.chromecast])
    }

    @MainActor @Observable
    fileprivate final class State {
        var chatID = "shared-chat"
        var visible = true
        var pulse = 0
    }

    @MainActor
    fileprivate final class Receipt {
        var owner: WorkspaceRightPanelSpoilerPresentation?
        var binding: RightPanelSpoilerBinding?
        var chatID: String?
        var didUnmount = false
        private var markers: [RightPanelSection: NSView] = [:]
        func install(_ marker: NSView, section: RightPanelSection) {
            markers[section] = marker
        }
        func matches(_ collapsed: Set<RightPanelSection>, in window: NSWindow) -> Bool {
            guard !didUnmount, let binding else { return false }
            return RightPanelSection.allCases.allSatisfy { section in
                let mounted = markers[section]?.window === window
                return binding.isCollapsed(section) == collapsed.contains(section)
                    && mounted == !collapsed.contains(section)
            }
        }
    }

    private struct Marker: NSViewRepresentable {
        let receipt: Receipt
        let section: RightPanelSection
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            receipt.install(view, section: section)
            return view
        }
        func updateNSView(_ view: NSView, context: Context) { receipt.install(view, section: section) }
    }

    private struct SceneProbe: View {
        let state: State
        let receipt: Receipt
        var body: some View {
            VStack {
                if state.visible {
                    PanelProbe(chatID: state.chatID, pulse: state.pulse, receipt: receipt)
                } else {
                    Text(verbatim: "Hidden")
                }
            }
        }
    }

    private struct PanelSnapshot: Equatable {
        let chat: String
        let collapsed: Set<RightPanelSection>
        let pulse: Int
    }

    private struct PanelProbe: View {
        @Environment(WorkspaceRightPanelSpoilerPresentation.self) private var owner
        let chatID: String
        let pulse: Int
        let receipt: Receipt

        var body: some View {
            let chat = chatID
            let binding = owner.binding(chatID: chat)
            let snapshot = PanelSnapshot(chat: chat, collapsed: Set(RightPanelSection.allCases.filter {
                binding.isCollapsed($0)
            }), pulse: pulse)
            VStack(spacing: 2) {
                ForEach(RightPanelSection.allCases, id: \.self) { section in
                    Button(section.rawValue) { binding.toggle(section) }
                    if !binding.isCollapsed(section) {
                        Marker(receipt: receipt, section: section).frame(width: 120, height: 20)
                    }
                }
                Text(verbatim: String(pulse))
            }
            .onChange(of: snapshot, initial: true) { _, next in
                receipt.owner = owner
                receipt.binding = binding
                receipt.chatID = next.chat
                receipt.didUnmount = false
            }
            .onDisappear { receipt.didUnmount = true }
        }
    }

    private func mount<V: View>(_ content: V, index: Int) -> NSWindow {
        let frame = NSRect(x: -20_000 + CGFloat(index * 450), y: -20_000, width: 400, height: 500)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentView = NSHostingView(rootView: content)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func close(_ window: NSWindow) {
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
