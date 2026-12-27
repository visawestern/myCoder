import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import class SQLite.Connection
import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
private final class PointOrdinaryCapture {
    struct Display {
        let owner: PointInspectorOwner
        let page: PointCopy
        let details: PointTaskDetails
        let pageSelection: Binding<PointCopy>
        let size: CGSize
    }
    var scene: UUID?
    var frames: [String: CGRect] = [:]
    var display: Display?
    var refused: PointInspectorOwner?

    func fixture() -> PointRequestSheetFixture {
        .init(language: .english,
            palette: .init(textPrimary: .black, textSecondary: .gray, textMuted: .gray),
            background: .white,
            present: { [weak self] owner, page, details, binding, size in
                self?.display = .init(owner: owner, page: page, details: details, pageSelection: binding, size: size)
            }, unavailable: { [weak self] owner in self?.refused = owner })
    }

    func clear() {
        display = nil
        refused = nil
    }
}

private struct PointOrdinaryCard: Identifiable {
    let id = UUID()
    let owner: PointInspectorOwner
    let snapshot: PointRequestSnapshot
    let row: Message
}

@MainActor @Observable
private final class PointOrdinaryPresentation {
    var card: PointOrdinaryCard?
}

@MainActor
private struct PointOrdinaryMount: View {
    @Environment(\.passiveTextPoolOwnerID) private var scene
    let panel: ChatPanelView
    let presentation: PointOrdinaryPresentation
    let capture: PointOrdinaryCapture

    var body: some View {
        HStack(spacing: 0) {
            panel
                .onPreferenceChange(ChatRowFrameKey.self) { capture.frames = $0 }
                .frame(width: 890, height: 570)
            ZStack {
                Color.clear
                if let card = presentation.card {
                    PointRequestSheet(snapshot: card.snapshot, message: card.row, owner: card.owner,
                                      fixture: capture.fixture())
                        .id(card.id)
                }
            }
            .frame(width: 720, height: 570)
        }
        .onAppear { capture.scene = scene }
        .onChange(of: scene) { _, value in capture.scene = value }
    }
}

@MainActor
private final class PointOrdinaryWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private enum PointOrdinaryFixtureError: Error { case noOffscreenFrame }

/// Uses the ordinary mounted chat feed and exact same scene owner for the
/// actual passive request sheet. The fixed pane exists while the card is absent
/// so displaying a card does not itself resize the chat. Nothing invokes a
/// composer, provider, model, command, note action or native modal.
@MainActor
@Suite("Ordinary chat and passive point request coexistence", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_POINT_ORDINARY_COMPOSITION"] == "1"
                    && AppLog.scopedTestLogDestination != nil))
struct NativePointOrdinaryPanelIntegrationTests {
    private struct Request {
        let chat: ChatSession
        let snapshot: PointRequestSnapshot
        let sources: [PointTaskEvent]
    }

    private struct RawPart: Equatable {
        let id: String
        let type: String
        let text: String?
        let order: Int
    }

    private struct RawRow: Equatable {
        let id: String
        let session: String
        let role: String
        let body: String
        let date: Date
        let metadata: String?
        let parts: [RawPart]
    }

    private struct Visit {
        let card: PointOrdinaryCard
        let historyVisit: UUID
    }

    @Test("Actual normal ChatPanel and request overview, memory, timeline and review share the scene without changing its reading anchor")
    func composedRead() async throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let oldLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = oldLanguage }
        let defaults = TestDefaults("ordinary-point-composition")
        defer { defaults.removeDomain() }
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ordinary-point-\(UUID().uuidString)")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices())
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment)
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings {
            $0.indexRepositories = false
            $0.indexNewFolders = false
        }
        try #require(!state.serverConnected && !FileManager.default.fileExists(atPath: home.path)
            && !FileManager.default.fileExists(atPath: state.registryHomeDirectory.path))
        let root = home.appendingPathComponent("project").path
        let workspace = Workspace(id: root, name: "Synthetic isolated project", path: root)
        try db.insertProject(id: root, name: workspace.name, path: root)
        let a = try seed(db, bridge: bridge, root: root, generation: generation, label: "A")
        let b = try seed(db, bridge: bridge, root: root, generation: generation, label: "B")
        let requests = [a, b]
        let raw = try history(db, requests: requests)
        let eventsA = try #require(try db.pointEvents(scope: scope(a), generation: generation))
        let eventsB = try #require(try db.pointEvents(scope: scope(b), generation: generation))
        state.sessions = requests.map(\.chat)
        state.selectedWorkspace = workspace
        state.selectedSession = a.chat
        try #require(state.contextMode == .normal)
        try sql.execute("PRAGMA query_only = ON")
        let before = sql.totalChanges

        let store = MessageStore(bridge: bridge)
        let scrollBridge = environment.chatScrollBridge
        try #require(scrollBridge !== ChatScrollBridge.shared)
        let capture = PointOrdinaryCapture(), presentation = PointOrdinaryPresentation()
        let panel = ChatPanelView(messageStore: store) { _ in }
        let view = PointOrdinaryMount(panel: panel, presentation: presentation, capture: capture)
            .modifier(WorkspaceSidebarSceneScope(databaseBridge: bridge))
            .environmentObject(state)
            .environment(environment)
            .environment(state.uiServices)
            .defaultAppStorage(defaults)
        let window = try mount(view)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        try await waitForChat(a, visit: "initial A", state: state, store: store, bridge: scrollBridge,
                              capture: capture, window: window)
        let firstA = try await inspect(a, visitName: "initial A", state: state, store: store, bridge: scrollBridge,
                                       capture: capture, presentation: presentation, window: window)
        capture.clear()
        state.selectedSession = b.chat
        try await waitForChat(b, visit: "switched B", state: state, store: store, bridge: scrollBridge,
                              capture: capture, window: window)
        try await wait(window, phase: "switched B / old A refused", diagnostics: { self.diagnostics(b, state: state,
            store: store, bridge: scrollBridge, capture: capture) }) { capture.refused == firstA.card.owner }
        #expect(capture.display == nil)
        let visitB = try await inspect(b, visitName: "switched B", state: state, store: store, bridge: scrollBridge,
                                       capture: capture, presentation: presentation, window: window)
        #expect(visitB.historyVisit != firstA.historyVisit)

        capture.clear()
        state.selectedSession = a.chat
        try await waitForChat(a, visit: "returned A", state: state, store: store, bridge: scrollBridge,
                              capture: capture, window: window)
        try await wait(window, phase: "returned A / old B refused", diagnostics: { self.diagnostics(a, state: state,
            store: store, bridge: scrollBridge, capture: capture) }) { capture.refused == visitB.card.owner }
        #expect(capture.display == nil)
        let scene = try #require(capture.scene)
        #expect(!firstA.card.owner.isCurrent(state, scene: scene))
        capture.clear()
        presentation.card = .init(owner: firstA.card.owner, snapshot: firstA.card.snapshot, row: firstA.card.row)
        try await wait(window, phase: "returned A / stale original A refused", diagnostics: { self.diagnostics(a, state: state,
            store: store, bridge: scrollBridge, capture: capture) }) { capture.refused == firstA.card.owner }
        #expect(capture.display == nil)
        let returnedA = try await inspect(a, visitName: "returned A", state: state, store: store, bridge: scrollBridge,
                                          capture: capture, presentation: presentation, window: window)
        #expect(returnedA.historyVisit != firstA.historyVisit && returnedA.historyVisit != visitB.historyVisit)
        #expect(returnedA.card.owner != firstA.card.owner)
        // This marker still serves the unchanged active spec-node lifecycle;
        // the returned local scene must instead prove its own retained read.
        #expect(store.loadedSessionID == b.chat.id)
        #expect(store.hasCompletedPassiveLocalHistory(sessionID: a.chat.id, visitID: returnedA.historyVisit))
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: a.chat.id, visitID: firstA.historyVisit))
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: b.chat.id, visitID: returnedA.historyVisit))

        #expect(!state.serverConnected && state.contextMode == .normal && !store.hasUnsavedHistoryChanges)
        #expect(sql.totalChanges == before)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        #expect(try history(db, requests: requests) == raw)
        #expect(try db.pointEvents(scope: scope(a), generation: generation) == eventsA)
        #expect(try db.pointEvents(scope: scope(b), generation: generation) == eventsB)
    }

    private func seed(_ db: DatabaseManager, bridge: DatabaseBridge, root: String,
                      generation: DatabaseStartupReadReceipt, label: String) throws -> Request {
        let chat = ChatSession(id: "ordinary-point-chat-" + label, title: label, directory: root,
                               contextModeRaw: ContextMode.normal.rawValue)
        try db.insertSession(id: chat.id, projectId: root, title: label, directory: root)
        let prior = try savePair(bridge, chat: chat, label: label + "-prior", prompt: "Prior synthetic request " + label,
                                 sources: [])
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: chat.id, projectRoot: root, workspaceRoot: root))
        let decision = try db.addPointNote(scope: scope, generation: generation, requestID: prior.requestID,
                                           kind: .decision, detail: label + " approved decision")
        let constraint = try db.addPointNote(scope: scope, generation: generation, requestID: prior.requestID,
                                             kind: .constraint, detail: label + " verified constraint")
        // Long ordinary history plus an already recorded point request at the
        // latest tail; these are stored fixture rows, never provider dispatches.
        try db.inTransaction {
            for i in 0..<150 {
                try db.insertMessage(id: label + "-user-" + String(i), sessionId: chat.id,
                                     role: "user", content: label + " saved ordinary question " + String(i))
                try db.insertMessage(id: label + "-answer-" + String(i), sessionId: chat.id,
                                     role: "assistant", content: label + " saved ordinary answer " + String(i))
            }
        }
        let sources = [constraint, decision]
        let current = try savePair(bridge, chat: chat, label: label + "-current",
            prompt: "Current synthetic request " + label, sources: sources)
        let requirement = try db.addPointNote(scope: scope, generation: generation, requestID: current.requestID,
                                             kind: .requirement, detail: label + " review one")
        _ = try db.addPointNote(scope: scope, generation: generation, requestID: current.requestID,
                                kind: .requirement, detail: label + " review two")
        _ = try db.addPointNote(scope: scope, generation: generation, requestID: current.requestID,
                                kind: .observed, detail: label + " independent local observation", reference: requirement.id)
        return .init(chat: chat, snapshot: current, sources: sources)
    }

    private func savePair(_ bridge: DatabaseBridge, chat: ChatSession, label: String, prompt: String,
                          sources: [PointTaskEvent]) throws -> PointRequestSnapshot {
        let now = Date()
        let snapshot = PointRequestSnapshot(requestID: label, userID: label + "-u", assistantID: label + "-a",
            mode: .pointContext, recordedAt: now, sessionID: chat.id, projectRoot: chat.directory, prompt: prompt,
            materials: [.init(key: label + "-guide", label: label + ".swift", fingerprint: "synthetic", status: .added)],
            sources: sources, omitted: 0)
        var metadata = MessageSendInfo(modelID: "fixture", providerID: "fixture", sentAt: now)
        metadata.pointRequest = snapshot
        let user = Message(id: snapshot.userID, role: .user, content: prompt, isFinished: true,
                           sendInfo: metadata, timestamp: now)
        let answer = Message(id: snapshot.assistantID, role: .assistant, content: "Saved synthetic answer " + label,
                             isFinished: true, timestamp: now)
        try #require(bridge.saveMessageReportingFailure(user, sessionId: chat.id))
        try #require(bridge.saveMessageReportingFailure(answer, sessionId: chat.id))
        return snapshot
    }

    private func scope(_ request: Request) throws -> PassiveRecordedFileJournalScope {
        try #require(PassiveRecordedFileJournalScope(sessionID: request.chat.id,
            projectRoot: request.chat.directory, workspaceRoot: request.chat.directory))
    }

    private func history(_ db: DatabaseManager, requests: [Request]) throws -> [RawRow] {
        try requests.flatMap { request in
            try db.getMessageTail(sessionId: request.chat.id, take: 400).map { row in
                let parts = try db.getMessageParts(messageId: row.id).map {
                    RawPart(id: $0.id, type: $0.type, text: $0.content, order: $0.sequenceOrder)
                }
                return .init(id: row.id, session: row.sessionId, role: row.role, body: row.content,
                             date: row.createdAt, metadata: row.metadata, parts: parts)
            }
        }
    }

    /// - Input: ordinary loaded chat and its actual native clip.
    /// - Output: visible latest user row on this host, ready for inspection.
    /// - What: no manually loaded MessageStore history can stand in for the actual mounted chat.
    /// - Dependencies: normal opening and native ChatRowFrameKey geometry.
    private func waitForChat(_ request: Request, visit: String, state: AppState, store: MessageStore, bridge: ChatScrollBridge,
                             capture: PointOrdinaryCapture, window: NSWindow) async throws {
        let ready = {
            guard state.selectedSession?.id == request.chat.id,
                  store.currentSessionID == request.chat.id,
                  store.hasCompletedPassiveLocalHistory(sessionID: request.chat.id, visitID: store.partsHydrationVisitID),
                  store.passiveLocalNavigatorReady, let native = bridge.scrollView,
                  native.window === window, native.contentView.window === window,
                  let document = native.documentView, document.window === window, document.isFlipped,
                  let frame = capture.frames[request.snapshot.userID] else { return false }
            let clip = bridge.currentSnapshot()
            return clip.maxOffsetY > 200 && clip.viewportHeight > 0 && frame.width > 0 && frame.height > 0
                && frame.maxY > clip.offsetY && frame.minY < clip.offsetY + clip.viewportHeight
                && ChatScrollLogic.isAtPhysicalBottom(offsetY: clip.offsetY, maxOffsetY: clip.maxOffsetY,
                    backingScale: bridge.scrollBackingScale)
        }
        let diagnostic = { self.diagnostics(request, state: state, store: store, bridge: bridge, capture: capture) }
        try await wait(window, phase: visit + " / ordinary native bottom", diagnostics: diagnostic, until: ready)
        try await ticks(window, count: 42)
        if !ready() { print("C01 ordinary settled bottom failed: " + visit + " " + diagnostic()) }
        try #require(ready(), "Ordinary native bottom must stay settled for this visit")
        try #require(!store.visibleUsesEagerFeedStack && capture.scene != nil)
        let pointRows = store.messages.filter { $0.role == .user && $0.sendInfo?.pointRequest != nil }.map(\.id)
        #expect(pointRows == [request.snapshot.userID])
        #expect(store.messages.last?.id == request.snapshot.assistantID)
    }

    /// - Input: loaded ordinary row, actual current scene and native document.
    /// - Output: all four genuine passive pages and invariant native reading anchor.
    /// - What: capture the real page selection only after layout. A one-pixel-away reader
    ///   must not move, remount or gain a new request by inspecting saved evidence.
    /// - Dependencies: ordinary ChatPanel scope and the existing PointRequestSheet fixture.
    private func inspect(_ request: Request, visitName: String, state: AppState, store: MessageStore, bridge: ChatScrollBridge,
                         capture: PointOrdinaryCapture, presentation: PointOrdinaryPresentation,
                         window: NSWindow) async throws -> Visit {
        let scene = try #require(capture.scene)
        let row = try #require(store.messages.first { $0.id == request.snapshot.userID })
        let snapshot = try #require(row.sendInfo?.pointRequest)
        #expect(snapshot == request.snapshot)
        let owner = try #require(PointInspectorOwner(app: state, scene: scene, session: request.chat.id,
                                                      snapshot: snapshot, message: row))
        let native = try #require(bridge.scrollView)
        let document = try #require(native.documentView)
        try #require(native.window === window && document.window === window)
        let pixel = 1 / bridge.scrollBackingScale
        let starting = bridge.currentSnapshot()
        try #require(pixel.isFinite && pixel > 0 && starting.maxOffsetY > 200)
        try #require(ChatScrollLogic.isAtPhysicalBottom(offsetY: starting.offsetY,
            maxOffsetY: starting.maxOffsetY, backingScale: bridge.scrollBackingScale))
        moveOnePixelUp(bridge, native: native)
        try await ticks(window, count: 16)
        let before = bridge.currentSnapshot()
        try #require(abs(before.maxOffsetY - before.offsetY - pixel) < pixel / 10)
        let baselineRow = try #require(capture.frames[request.snapshot.userID])
        try #require(baselineRow.maxY > before.offsetY && baselineRow.minY < before.offsetY + before.viewportHeight)
        let anchor = baselineRow.minY - before.offsetY
        let ids = store.messages.map(\.id)
        let savedSettings = state.settings
        let savedAccess = state.accessLevel
        let savedMode = state.contextMode
        let visit = store.partsHydrationVisitID
        let card = PointOrdinaryCard(owner: owner, snapshot: snapshot, row: row)
        capture.clear()
        presentation.card = card
        for page in [PointCopy.input, .notes, .timeline, .verification] {
            if page != .input {
                let shown = try #require(capture.display)
                shown.pageSelection.wrappedValue = page
            }
            try await wait(window, phase: visitName + " / page " + String(describing: page), diagnostics: {
                self.diagnostics(request, state: state, store: store, bridge: bridge, capture: capture)
            }) {
                capture.display?.owner == owner && capture.display?.page == page
                    && (capture.display?.size.height ?? 0) > 0
            }
            try await ticks(window, count: 8)
            let shown = try #require(capture.display)
            let after = bridge.currentSnapshot()
            let liveRow = try #require(capture.frames[request.snapshot.userID])
            #expect(shown.details.verifiedSources == request.sources)
            #expect(shown.details.verifiedSources.map(\.kind) == [.constraint, .decision])
            #expect(shown.details.events.allSatisfy { $0.requestID == request.snapshot.requestID })
            #expect(PointTaskReview.rows(shown.details.events).map(\.evidence?.kind) == [.observed, nil])
            #expect(capture.refused == nil && bridge.scrollView === native && native.documentView === document)
            #expect(abs(after.offsetY - before.offsetY) < pixel && abs(after.maxOffsetY - before.maxOffsetY) < pixel)
            #expect(abs(liveRow.minY - after.offsetY - anchor) < pixel)
            #expect(liveRow.maxY > after.offsetY && liveRow.minY < after.offsetY + after.viewportHeight)
            #expect(store.messages.map(\.id) == ids && store.partsHydrationVisitID == visit)
            #expect(state.settings == savedSettings && state.accessLevel == savedAccess && state.contextMode == savedMode)
        }
        return .init(card: card, historyVisit: visit)
    }

    /// - Input: real synthetic chat clip.
    /// - Output: physical one-pixel-away reading offset using ordinary bridge bookkeeping.
    /// - What: direct offscreen fixture movement only, no system event or assistant request.
    /// - Dependencies: read current native clip, then confirm the same local movement.
    private func moveOnePixelUp(_ bridge: ChatScrollBridge, native: NSScrollView) {
        let before = bridge.currentSnapshot()
        let target = before.maxOffsetY - 1 / bridge.scrollBackingScale
        bridge.noteUserScrollIntent(towardTail: target > before.offsetY)
        let version = bridge.userScrollInputVersion
        let clip = native.contentView
        clip.scroll(to: CGPoint(x: clip.bounds.origin.x, y: target))
        native.reflectScrolledClipView(clip)
        bridge.confirmBottomCommand(version, requestedOffset: target, before: before,
                                    after: bridge.currentSnapshot(), in: native)
    }

    private func mount<V: View>(_ view: V) throws -> NSWindow {
        let host = NSHostingView(rootView: view)
        let x = (NSScreen.screens.map(\.frame.minX).min() ?? 0) - 20_000
        let y = (NSScreen.screens.map(\.frame.minY).min() ?? 0) - 20_000
        let frame = NSRect(x: x, y: y, width: 1610, height: 570)
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = PointOrdinaryWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        guard NSScreen.screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else {
            window.contentView = nil
            window.close()
            throw PointOrdinaryFixtureError.noOffscreenFrame
        }
        window.orderBack(nil)
        guard window.alphaValue == 0, !window.isKeyWindow, !window.isMainWindow,
              !window.canBecomeKey, !window.canBecomeMain,
              NSScreen.screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            throw PointOrdinaryFixtureError.noOffscreenFrame
        }
        return window
    }

    /// - Input: existing synthetic native geometry and selection state.
    /// - Output: bounded failure diagnostics with fixture IDs and numeric observations only.
    /// - What: diagnoses the missing readiness or passive display stage without any extra reads.
    /// - Dependencies: point fixture and ordinary mounted bridge.
    private func diagnostics(_ request: Request, state: AppState, store: MessageStore,
                             bridge: ChatScrollBridge, capture: PointOrdinaryCapture) -> String {
        let clip = bridge.currentSnapshot()
        let native = bridge.scrollView
        return "selected=\(state.selectedSession?.id ?? "none") current=\(store.currentSessionID ?? "none")"
            + " loaded=\(store.loadedSessionID ?? "none") navigator=\(store.passiveLocalNavigatorReady)"
            + " passiveReady=\(store.hasCompletedPassiveLocalHistory(sessionID: request.chat.id, visitID: store.partsHydrationVisitID))"
            + " native=\(native != nil) host=\(native?.window != nil) flipped=\(native?.documentView?.isFlipped ?? false)"
            + " offset=\(clip.offsetY) max=\(clip.maxOffsetY) viewport=\(clip.viewportHeight) pixel=\(1 / bridge.scrollBackingScale)"
            + " pinned=\(store.isPinnedToBottom) frame=\(String(describing: capture.frames[request.snapshot.userID]))"
            + " raw=\(store.messages.count) last=\(store.messages.last?.id ?? "none") frames=\(capture.frames.count)"
            + " scene=\(capture.scene != nil) displayed=\(capture.display?.owner.request ?? "none")"
            + " page=\(String(describing: capture.display?.page)) size=\(String(describing: capture.display?.size))"
            + " refused=\(capture.refused?.request ?? "none")"
    }

    private func wait(_ window: NSWindow, phase: String, diagnostics: () -> String,
                      until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            try await ticks(window, count: 1)
            if condition() {
                print("C01 native composition reached [" + phase + "]")
                return
            }
        } while ContinuousClock.now < deadline
        if !condition() { print("C01 native composition wait failed [" + phase + "]: " + diagnostics()) }
        try #require(condition(), "C01 native composition stage: \(phase)")
    }

    private func ticks(_ window: NSWindow, count: Int) async throws {
        for _ in 0..<count {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
        }
    }
}
