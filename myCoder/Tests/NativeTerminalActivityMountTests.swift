import AppKit
import SwiftUI
import Testing
@testable import MyCoderUI
import MyCoderTestSupport

@MainActor
@Suite("Mounted right terminal", .serialized)
struct NativeTerminalActivityMountTests {
    private actor SnapshotFeed {
        private var rows: [BackgroundCommandTask] = []
        private(set) var sessions: [String] = []

        func setRows(_ rows: [BackgroundCommandTask]) {
            self.rows = rows
        }

        func read(_ sessionID: String) -> [BackgroundCommandTask] {
            sessions.append(sessionID)
            return rows.filter { $0.sessionID == sessionID }
        }
    }

    @Test("The empty mounted section receives the first task, empties, then receives another")
    func emptyMountKeepsItsReadSubscription() async throws {
        _ = NSApplication.shared
        let defaults = TestDefaults("terminal-activity-mount")
        defer { defaults.removeDomain() }
        let state = AppState(defaults: defaults)
        let sessionID = "synthetic-terminal"
        state.selectedSession = ChatSession(id: sessionID)
        let feed = SnapshotFeed()
        let notifications = NotificationCenter()
        let panel = TerminalSection(
            spoiler: RightPanelSpoilerBinding(collapsed: [], onToggle: { _ in }),
            notifications: notifications,
            readSnapshot: { await feed.read($0) }
        )
        .environmentObject(state)
        .environment(state.environment)
        .environment(state.uiServices)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)

        let host = NSHostingView(rootView: panel)
        let window = NSWindow(
            contentRect: NSRect(x: -22000, y: -22000, width: 360, height: 260),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.close()
        }

        try await waitUntil(in: host) { height in
            let reads = await feed.sessions
            return reads == [sessionID] && height <= 0.5
        }
        for (id, readCount) in [("first", 2), ("second", 4)] {
            await feed.setRows([
                BackgroundCommandTask(id: id, command: "synthetic display",
                                      workingDirectory: "/synthetic", sessionID: sessionID)
            ])
            notifications.post(name: .backgroundCommandChanged, object: nil)
            try await waitUntil(in: host) { height in
                let reads = await feed.sessions
                return reads.count == readCount && height > 20
            }
            await feed.setRows([])
            notifications.post(name: .backgroundCommandChanged, object: nil)
            try await waitUntil(in: host) { height in
                let reads = await feed.sessions
                return reads.count == readCount + 1 && height <= 0.5
            }
        }
        #expect(await feed.sessions == Array(repeating: sessionID, count: 5))
    }

    private func waitUntil(in host: NSView, condition: (CGFloat) async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if await condition(host.fittingSize.height) { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        try #require(await condition(host.fittingSize.height))
    }
}
