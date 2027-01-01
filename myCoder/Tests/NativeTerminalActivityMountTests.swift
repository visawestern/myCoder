import AppKit
import Foundation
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
        let seededPalette = try seedPaletteInExactTestProcess()
        _ = NSApplication.shared
        let defaults = TestDefaults("terminal-activity-mount")
        defer { defaults.removeDomain() }
        let database = DatabaseManager.createInMemory()
        try #require(database.isInMemory && database.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: database,
                                    apiKeyStore: ProviderAPIKeyStore(defaultsSuiteName: defaults.suiteName))
        let workspace = WorkspaceSharedServices(database: database)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: workspace)
        // Do not let constructing an offscreen terminal restore a CEO snapshot
        // from AppActionRouter's ambient Foundation temporary home.
        let ceo = CEOModeController(ports: .init(persist: { _ in }, restore: { nil }))
        let uiServices = AppUIServices(ceo: ceo)
        let state = AppState(defaults: defaults, databaseBridge: bridge,
                             environment: environment, uiServices: uiServices)
        try #require(state.defaults === defaults && state.databaseBridge === bridge)
        try #require(state.databaseBridge.db === database)
        try #require(state.environment === environment && state.uiServices === uiServices)
        try #require(state.uiServices.ceo === ceo)
        if seededPalette {
            try #require(state.appTheme == .dark && Color.mimo.appThemeNow == .dark)
        }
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
        .defaultAppStorage(defaults)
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
            return reads == [sessionID] && height > 20
        }
        let emptyHeight = host.fittingSize.height
        for (id, readCount) in [("first", 2), ("second", 4)] {
            await feed.setRows([
                BackgroundCommandTask(id: id, command: "synthetic display",
                                      workingDirectory: "/synthetic", sessionID: sessionID),
                BackgroundCommandTask(id: id + "-2", command: "synthetic display 2",
                                      workingDirectory: "/synthetic", sessionID: sessionID)
            ])
            notifications.post(name: .backgroundCommandChanged, object: nil)
            try await waitUntil(in: host) { height in
                let reads = await feed.sessions
                return reads.count == readCount && height > emptyHeight
            }
            await feed.setRows([])
            notifications.post(name: .backgroundCommandChanged, object: nil)
            try await waitUntil(in: host) { height in
                let reads = await feed.sessions
                return reads.count == readCount + 1 && abs(height - emptyHeight) <= 0.5
            }
        }
        #expect(await feed.sessions == Array(repeating: sessionID, count: 5))
    }

    /// Never change the shared palette in a broad test run. A dedicated process
    /// must explicitly opt in AND declare this one exact Swift Testing filter.
    private func seedPaletteInExactTestProcess() throws -> Bool {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MYCODER_QA_NATIVE_TERMINAL_PALETTE"] == "1" else { return false }
        try #require(TestRunDetector.isRunningTests && environment["MIMO_TEST_MODE"] == "1")
        try #require(environment["MYCODER_SCOPED_TEST_TARGET"] == "myCoderTests")
        try #require(environment["MYCODER_LIVE_TESTS"] == "0" && environment["MIMO_LIVE_TESTS"] == "0")
        let exactFilter = #"^myCoderTests[.]NativeTerminalActivityMountTests/emptyMountKeepsItsReadSubscription(\(\))?$"#
        let arguments = CommandLine.arguments
        var filters: [String] = []
        for (index, argument) in arguments.enumerated() {
            if argument == "--filter", index + 1 < arguments.count {
                filters.append(arguments[index + 1])
            } else if argument.hasPrefix("--filter=") {
                filters.append(String(argument.dropFirst("--filter=".count)))
            }
        }
        try #require(filters == [exactFilter], "The palette opt-in requires an exclusive exact terminal filter")
        Color.mimo.setTheme(.dark)
        return true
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
