import AppKit
import Darwin
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// A session-local deny transport. Even the ordinary Git refresh fallback
/// cannot reach a daemon, resolve a provider, or send a model request.
private final class OrdinaryNavigationDenyNetwork: URLProtocol {
    static let deniedDomain = "myCoder.ordinary-navigation-fixture.transport-denied"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: NSError(domain: Self.deniedDomain, code: 1))
    }

    override func stopLoading() {}
}

@MainActor
enum OrdinaryNavigationTestIsolation {
    /// - Input: synthetic AppState whose ordinary opening may schedule a late Git refresh.
    /// - Output: a verified per-client deny-only transport, retained by that synthetic client.
    /// - What: late unstructured refreshes keep being denied; never invalidate a successful session at fixture teardown.
    /// - Dependencies: ephemeral URLSession and its rejecting URLProtocol.
    static func installVerifiedTransport(on state: AppState) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OrdinaryNavigationDenyNetwork.self]
        let transport = URLSession(configuration: configuration)
        let host = "ordinary-native-fixture-" + UUID().uuidString.lowercased() + ".invalid"
        let client = MimoServeClient(host: host, port: 1, session: transport)
        state.mimoClient = client
        state.serverConnectionManager = MimoServeConnectionManager(client: client)
        var denied = false
        do {
            _ = try await client.vcsDiff()
        } catch {
            denied = (error as NSError).domain == OrdinaryNavigationDenyNetwork.deniedDomain
        }
        if !denied { transport.invalidateAndCancel() }
        try #require(denied, "The actual client, including Git fallback, must use the per-session deny transport")
        // The injected client (including any outstanding synthetic refresh)
        // retains this ephemeral denying session until the last owner releases it.
    }

    static func requireOpeningLog(_ url: URL, sessionID: String) throws {
        try #require(AppLog.scopedTestLogDestination == url)
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        #expect(lines.contains(where: { $0.contains("open chat from DB:") && $0.contains("id=" + sessionID) }))
    }
}

@MainActor
private final class OrdinaryFocusFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct OrdinaryChatMountedFocusTests {
    @MainActor
    private final class Geometry {
        var frames: [String: CGRect] = [:]
        var focusFrame: ChatFocusGeometryFrame?
        weak var fixtureWindow: NSWindow?
        let started = Date()
        var events: [String] = []
        var seenFeed: Bool?
        var clearStack: [String]?
        var clearAddresses: [String] = []
        var samplesAtClear: [ChatScrollSample] = []

        /// Observe only this mounted test's local bridge and final selected feed.
        /// The diagnostics do not admit or move a reader, publish UI state, or
        /// change the original acceptance deadline.
        func record(_ event: String) {
            guard events.count < 100 else { return }
            events.append(String(format: "%.6f ", Date().timeIntervalSince(started)) + event)
        }

        func native(_ bridge: ChatScrollBridge) -> String {
            guard let window = fixtureWindow, let scroll = bridge.scrollView, scroll.window === window,
                  let document = scroll.documentView, document.window === window else { return "unbound" }
            let sample = bridge.snapshot(for: scroll)
            return "doc=\(ObjectIdentifier(document)) scroll=\(ObjectIdentifier(scroll)) "
                + "clip=\(scroll.contentView.bounds) offset=\(sample.offsetY) max=\(sample.maxOffsetY) "
                + "document=\(document.frame.size) input=\(bridge.userScrollInputVersion) "
                + "wheel=\(bridge.wheelEventsObserved) live=\(bridge.isLiveScrolling)"
        }

        func sawFeed(_ ids: [String], target: String) {
            let rendered = ids.contains(where: { $0.utf8.elementsEqual(target.utf8) })
            guard seenFeed != rendered else { return }
            seenFeed = rendered
            record("feed: targetRendered=\(rendered) count=\(ids.count)")
        }

        func sawFocusPackets(_ packets: [ChatFocusGeometryFrame], target: String,
                             pending: Bool, bridge: ChatScrollBridge) {
            let matches = packets.filter { $0.target.messageID.utf8.elementsEqual(target.utf8) }
            let details = matches.prefix(4).map {
                "nonce=\($0.target.nonce) measurement=\($0.target.measurement) "
                    + "revision=\($0.target.sourceRevision) rect=\($0.rect)"
            }.joined(separator: " | ")
            record("focus preference: all=\(packets.count) target=\(matches.count) "
                + "pending=\(pending) " + details + " " + native(bridge))
        }

        /// The observation callback fires synchronously at the exact mutation,
        /// before the outer preference or the polling loop can miss that edge.
        /// The raw image-relative return PCs preserve the precise retire path
        /// even if the private Swift function cannot be symbolized in-process.
        func recordClear(_ bridge: ChatScrollBridge) {
            guard clearStack == nil else { return }
            record("focus request will change; feed=\(String(describing: seenFeed)) "
                + "previous outer packet=\(String(describing: focusFrame?.rect)) " + native(bridge))
            samplesAtClear = bridge.samples
            clearStack = Thread.callStackSymbols
            clearAddresses = Thread.callStackReturnAddresses.prefix(56).compactMap { item in
                let pc = UInt(truncatingIfNeeded: item.uint64Value)
                guard let address = UnsafeRawPointer(bitPattern: pc) else { return nil }
                var image = Dl_info()
                guard dladdr(address, &image) != 0, let base = image.dli_fbase,
                      let path = image.dli_fname else { return "pc=0x" + String(pc, radix: 16) }
                let load = UInt(bitPattern: UnsafeRawPointer(base))
                guard pc >= load else { return nil }
                let name = URL(fileURLWithPath: String(cString: path)).lastPathComponent
                return "\(name) pc=0x" + String(pc, radix: 16) + " load=0x" + String(load, radix: 16)
                    + " relative=0x" + String(pc - load, radix: 16)
            }
        }

        func report(_ bridge: ChatScrollBridge) {
            print("P01 focus diagnostic: retirementObserved=\(clearStack != nil)")
            for event in events { print("P01 focus event " + event) }
            for (label, samples) in [("at retirement", samplesAtClear), ("at final", bridge.samples)] {
                for sample in samples.suffix(80) {
                    print("P01 native sample \(label): "
                        + String(format: "%.6f", sample.at.timeIntervalSince(started))
                        + " y=\(sample.offsetY) max=\(sample.maxOffsetY)")
                }
            }
            for line in clearStack?.prefix(56) ?? [] { print("P01 retire stack " + line) }
            for line in clearAddresses { print("P01 retire image " + line) }
        }
    }

    @Test("A focus request received before native attachment remains pending until its ordinary reader can reach the stored row",
          .enabled(if: AppLog.scopedTestLogDestination != nil), arguments: [false, true])
    func preAttachmentFocusReachesOwnedRow(assistantTarget: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        let log = try #require(AppLog.scopedTestLogDestination, "Run with an explicit validated test scratch")
        _ = NSApplication.shared
        let defaults = TestDefaults("ordinary-mounted-focus")
        defer { defaults.removeDomain() }
        let db = DatabaseManager.createInMemory()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let database = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: database,
                                         workspaceServices: WorkspaceSharedServices())
        let state = AppState(defaults: defaults, databaseBridge: database, environment: environment)
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        try #require(db.isInMemory && !state.serverConnected)
        var chat = state.createStandaloneSession(title: "Native focus fixture")
        // No local repository or user workspace participates in this fixture.
        chat.directory = ""
        try db.inTransaction {
            for index in 0..<300 {
                let role = assistantTarget && index == 270 ? "assistant" : "user"
                try db.insertMessage(id: "m\(index)", sessionId: chat.id, role: role,
                                     content: "Synthetic row \(index)", isFinished: true)
            }
        }
        state.upsertSession(chat)
        let target = "m270"
        state.requestMessageFocus(sessionID: chat.id, messageID: target)
        let bridge = environment.chatScrollBridge
        try #require(bridge !== ChatScrollBridge.shared && bridge.scrollView == nil)
        try #require(state.messageFocusRequest?.messageID == target)
        let geometry = Geometry()
        let store = MessageStore(bridge: database)
        var reader = ChatPanelView(messageStore: store) { _ in }
        #if DEBUG
        reader.didPresentFeed = { ids in geometry.sawFeed(ids, target: target) }
        #endif
        let panel = reader
            .onPreferenceChange(ChatRowFrameKey.self) { geometry.frames = $0 }
            .onPreferenceChange(ChatFocusGeometryFrameKey.self) { frames in
                geometry.sawFocusPackets(frames, target: target,
                                         pending: state.messageFocusRequest?.messageID == target, bridge: bridge)
                if frames.count == 1, let receipt = frames.first, receipt.target.messageID == target {
                    geometry.focusFrame = receipt
                }
            }
            .environmentObject(state)
            .environment(environment)
            .environment(state.uiServices)
            .defaultAppStorage(defaults)

        let frame = NSRect(x: -19000, y: -19000, width: 890, height: 570)
        let window = OrdinaryFocusFixtureWindow(contentRect: frame, styleMask: [.borderless],
                                                backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        geometry.fixtureWindow = window
        withObservationTracking {
            _ = state.presentation.messageFocusRequest
        } onChange: { [weak geometry, weak bridge] in
            MainActor.assumeIsolated {
                guard let geometry, let bridge else { return }
                geometry.recordClear(bridge)
            }
        }
        window.contentView = NSHostingView(rootView: panel)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.close()
        }
        let deadline = ContinuousClock.now + .seconds(6)
        var lastTransition = ""
        while !reached(target, assistantTarget: assistantTarget, geometry: geometry, bridge: bridge, window: window, state: state)
                && ContinuousClock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let transition = focusTransition(target, geometry: geometry, bridge: bridge,
                                             window: window, state: state, store: store)
            if transition != lastTransition {
                lastTransition = transition
                print("P01 ordinary focus: " + transition)
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        let sample = bridge.currentSnapshot()
        let row = geometry.frames[target] ?? geometry.focusFrame?.rect
        print("P01 ordinary focus final: offset=\(sample.offsetY), max=\(sample.maxOffsetY), "
              + "viewport=\(sample.viewportHeight), targetFrame=\(String(describing: row)), frames=\(geometry.frames.count)")
        geometry.report(bridge)
        try #require(reached(target, assistantTarget: assistantTarget, geometry: geometry, bridge: bridge, window: window, state: state))
        #expect(geometry.clearStack != nil, "A consumed request must produce an exact retirement witness")
        #expect(store.loadedSessionID == chat.id && store.messages.count == ChatWindowLogic.initialTail)
        #expect(geometry.focusFrame?.target.messageID == target)
        if assistantTarget { #expect(geometry.frames[target] == nil) }
        #expect(!store.isPinnedToBottom && state.messageFocusRequest == nil && state.shellActionNotice == nil)
        try OrdinaryNavigationTestIsolation.requireOpeningLog(log, sessionID: chat.id)
    }

    /// - Input: synthetic fixture's request, stored tail, row preference and native binding.
    /// - Output: compact transitions without observing any real chat contents.
    /// - What: distinguish a lost focus token from a missing or laid-out but offscreen target.
    /// - Dependencies: actual ordinary panel, message store and owned bridge.
    private func focusTransition(_ target: String, geometry: Geometry, bridge: ChatScrollBridge,
                                 window: NSWindow, state: AppState, store: MessageStore) -> String {
        let scroll = bridge.scrollView
        let sample = bridge.currentSnapshot()
        let targetVisible = (geometry.frames[target] ?? geometry.focusFrame?.rect).map {
            $0.maxY > sample.offsetY && $0.minY < sample.offsetY + sample.viewportHeight
        } ?? false
        return "pending=\(state.messageFocusRequest?.messageID == target), "
            + "selected=\(state.selectedSession?.id == store.currentSessionID), "
            + "loaded=\(store.loadedSessionID != nil), loading=\(store.isLoadingMessages), "
            + "rows=\(store.messages.count), targetResident=\(store.messages.contains { $0.id == target }), "
            + "mounted=\(scroll?.window === window), document=\(String(describing: scroll?.documentView.map(ObjectIdentifier.init))), "
            + "input=\(bridge.userScrollInputVersion), live=\(bridge.isLiveScrolling), pinned=\(store.isPinnedToBottom), "
            + "targetFrame=\(geometry.frames[target] != nil), targetVisible=\(targetVisible), "
            + "atBottom=\(ChatScrollLogic.isAtPhysicalBottom(offsetY: sample.offsetY, maxOffsetY: sample.maxOffsetY, backingScale: bridge.scrollBackingScale)), "
            + "notice=\(state.shellActionNotice != nil)"
    }

    /// - Input: resolved row geometry, owned local bridge and original fixture window.
    /// - Output: actual current viewport intersection after the request was consumed.
    /// - What: neither mere loaded metadata nor the latest tail counts.
    /// - Dependencies: ordinary row preference and real native clip.
    private func reached(_ target: String, assistantTarget: Bool, geometry: Geometry, bridge: ChatScrollBridge,
                         window: NSWindow, state: AppState) -> Bool {
        let measuredFrame = assistantTarget ? geometry.focusFrame?.rect : geometry.frames[target]
        guard state.messageFocusRequest == nil,
              geometry.focusFrame?.target.messageID == target,
              let row = measuredFrame,
              let scroll = bridge.scrollView, scroll.window === window,
              scroll.documentView?.window === window else { return false }
        let sample = bridge.currentSnapshot()
        return sample.viewportHeight > 0 && row.height > 0
            && row.maxY > sample.offsetY && row.minY < sample.offsetY + sample.viewportHeight
            && !ChatScrollLogic.isAtPhysicalBottom(offsetY: sample.offsetY, maxOffsetY: sample.maxOffsetY,
                                                    backingScale: bridge.scrollBackingScale)
    }
}
