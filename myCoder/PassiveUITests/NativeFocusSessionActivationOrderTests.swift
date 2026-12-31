#if DEBUG
import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ORDINARY_PARTIAL_FAILURE"] == "1"
                 && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                 && AppLog.scopedTestLogDestination != nil))
struct NativeFocusSessionActivationOrderTests {
    @MainActor
    private final class InvisibleWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class MountedReader: ObservableObject {
        @Published var panel: ChatPanelView?
        var proxy: ScrollViewProxy?
        let mount = UUID()
    }

    /// Hosts a real native scroll probe and the exact panel's ordinary callbacks.
    /// The panel's synthetic body does not run its session observer for us.
    @MainActor
    private struct Reader: View {
        @ObservedObject var binding: MountedReader
        let target: String

        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        if let panel = binding.panel {
                            ChatScrollProbe(presentation: panel.ordinaryScrollPresentation(
                                proxy: proxy, mountID: binding.mount)).frame(width: 0, height: 0)
                        }
                        Color.clear.frame(height: 900)
                        Text("Synthetic target").id(target)
                        Color.clear.frame(height: 900)
                    }
                }
                .onAppear { binding.proxy = proxy }
            }
        }
    }

    @Test("A first native sample before session activation records intent but does not start a doomed focus landing")
    func earlyNativeArrival() async throws {
        try #require(TestRunDetector.isRunningTests)
        let defaults = TestDefaults("ordinary-focus-activation-order")
        defer { defaults.removeDomain() }
        let db = DatabaseManager.createInMemory()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-ordinary-partial-fixture-" + UUID().uuidString)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices())
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment)
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        let chat = ChatSession(title: "Synthetic focus activation", directory: ChatSession.standaloneProjectKey,
                               contextModeRaw: ContextMode.normal.rawValue)
        bridge.createSession(id: chat.id, projectId: ChatSession.standaloneProjectKey,
                             title: chat.title, directory: chat.directory)
        state.sessions = [chat]
        state.selectedSession = chat
        let store = MessageStore(bridge: bridge, historyTurnPhases: environment.turnPhases,
                                 initialRenderAppearance: (.black, true))
        store.currentSessionID = chat.id
        let target = "activation-assistant"
        store.append(Message(id: target, role: .assistant, content: "Synthetic target", isFinished: true),
                     to: chat.id)
        store.loadedSessionID = chat.id
        state.requestMessageFocus(sessionID: chat.id, messageID: target)
        let request = try #require(state.messageFocusRequest)
        let probe = MountedOrdinaryPartialFailureProbe(state: state, store: store, bridge: bridge,
                                                       defaults: defaults, sessionID: chat.id)
        var candidate = ChatPanelView(messageStore: store) { _ in }
        candidate.mountedOrdinaryPartialFailureProbe = probe
        let reader = MountedReader()
        let content = ZStack {
            candidate.frame(width: 0, height: 0)
            Reader(binding: reader, target: target)
        }
        .environmentObject(state)
        .environment(environment)
        .environment(state.uiServices)
        .defaultAppStorage(defaults)
        _ = NSApplication.shared
        let screens = NSScreen.screens.map(\.frame)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 20_000,
                           y: (screens.map(\.minY).min() ?? 0) - 20_000, width: 480, height: 320)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let previousKey = NSApp.keyWindow
        let window = InvisibleWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: content)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer { probe.clear(); window.orderOut(nil); window.contentView = nil; window.close() }
        for _ in 0..<120 {
            if probe.isReady, reader.proxy != nil { break }
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(15))
        }
        let mounted = try #require(probe.takeOnce())
        let proxy = try #require(reader.proxy)
        let native = environment.chatScrollBridge
        try #require(native !== ChatScrollBridge.shared && mounted.scrolledSessionID == nil)
        mounted.scrollTracking.enterReadingMount(reader.mount)
        native.activatePresentation(owner: mounted.scrollTracking, mountID: reader.mount)
        reader.panel = mounted
        defer {
            state.clearMessageFocus(id: request.id)
            mounted.scrollTracking.retireFocusIntent(request.id)
            mounted.scrollTracking.leaveReadingMount(reader.mount)
            native.deactivatePresentation(owner: mounted.scrollTracking, mountID: reader.mount)
        }
        for _ in 0..<120 {
            if mounted.scrollTracking.hasFocusIntent(request.id) { break }
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(15))
        }
        let document = try #require(native.readingDocument(owner: mounted.scrollTracking, mountID: reader.mount))
        let before = native.currentSnapshot()
        let inputVersion = native.userScrollInputVersion
        try #require(native.scrollView?.window === window && !window.isKeyWindow && NSApp.keyWindow === previousKey)
        try #require(mounted.scrollTracking.isReadingDocumentReady(document)
                     && mounted.scrollTracking.hasFocusIntent(request.id)
                     && mounted.scrolledSessionID == nil && !store.isLoadingMessages)
        #expect(state.messageFocusRequest?.id == request.id)
        #expect(mounted.scrollTracking.focusReveal == nil)
        #expect(mounted.scrollTracking.focusRead == nil)
        #expect(before.viewportHeight > 0 && before.offsetY == 0)

        // Force the exact deferred observer order; no timeout or fake input
        // stands in for the ownership transition.
        mounted.handleSessionChange(chat.id, proxy: proxy)
        let reveal = try #require(mounted.scrollTracking.focusReveal)
        #expect(reveal.request == request.id && mounted.stillOwnsReadingJump(reveal.jump))
        #expect(mounted.scrolledSessionID == chat.id && state.messageFocusRequest?.id == request.id)
        #expect(native.userScrollInputVersion == inputVersion && state.shellActionNotice == nil)
        #expect(native.readingDocument(owner: mounted.scrollTracking, mountID: reader.mount) == document)
    }
}
#endif
