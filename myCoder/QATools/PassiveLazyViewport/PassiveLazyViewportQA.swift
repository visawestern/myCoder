import AppKit
import Combine
import Foundation
import Observation
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

// This executable exists only in the explicitly enabled standalone QA graph.
// All rows, IDs, storage and native views are synthetic. Never AppEntry.
private let qaMarkerPrefix = "passive-reveal-"

private struct QAFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Fail immediately at the first missing real prerequisite; no synthetic success.
private func requireQA(_ condition: Bool, line: UInt = #line) throws {
    guard condition else { throw QAFailure(message: "Проверка условия не прошла, строка \(line)") }
}

private func requireQA<T>(_ value: T?, line: UInt = #line) throws -> T {
    guard let value else { throw QAFailure(message: "Нет требуемого наблюдения, строка \(line)") }
    return value
}

/// App log uses only the test process's own stdout.
private func qaLog(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
}

private final class UnexpectedWrites: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func record() { lock.lock(); count += 1; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@MainActor
fileprivate struct ProductionLazyFixtureLeaf: View, Equatable {
    let id: String
    let height: CGFloat
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.height == rhs.height
    }
    var body: some View {
        QAMarker(id: id).frame(width: 240, height: height)
    }
}

@MainActor @Observable
fileprivate final class ProductionLazyFixture {
    typealias Runtime = PassiveLazyPrependRuntime
    let baseScope: PassiveOrdinaryPrependRuntime.Geometry.Scope
    let capture: PassiveChatDisplayCapture
    let all: [Message]
    var feed: ChatFeedSnapshot
    var publication: Runtime.Publication
    var requestedID: String?
    @ObservationIgnored var sourceRevision: UUID
    @ObservationIgnored let runtime: Runtime
    @ObservationIgnored let ledger: PassiveChatRemountLedger
    @ObservationIgnored var nativeProxyCount = 0
    @ObservationIgnored var explicitProxyCount = 0
    @ObservationIgnored var onLazyViewportWake: (() -> Void)?

    init(projectRoot: String = "synthetic-production-lazy", hydrationVisitID: UUID = UUID()) throws {
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "fixture-production-lazy",
                                                displayGeneration: UUID())
        let scope = PassiveOrdinaryPrependRuntime.Geometry.Scope(owner: owner, projectRoot: projectRoot, hydrationVisitID: hydrationVisitID)
        let capture = PassiveChatDisplayCapture(chatID: owner.chatID, projectRoot: scope.projectRoot)
        let time = Date(timeIntervalSince1970: 42)
        let all: [Message] = (0..<150).flatMap { i in
            [Message(id: "prod-u\(i)", role: .user, content: "Question \(i)", isFinished: true, timestamp: time),
             Message(id: "prod-a\(i)", role: .assistant, content: "Answer \(i)", isFinished: true, timestamp: time)]
        }
        let raw = Array(all.suffix(60)), feed = ChatFeedRenderLogic.snapshot(from: raw)
        let runtime = Runtime(), ledger = PassiveChatRemountLedger(), source = UUID()
        let first = runtime.stageBody(scope: scope, sourceRevision: source, rawIDs: raw.map(\.id),
                                      displayedIDs: feed.messages.map(\.id), ledger: ledger)
        self.publication = try requireQA(first)
        self.runtime = runtime
        self.ledger = ledger
        self.sourceRevision = source
        self.baseScope = scope
        self.capture = capture
        self.all = all
        self.feed = feed
    }

    var remountScope: PassiveChatRemountLedger.Scope? {
        .init(sceneID: baseScope.owner.windowID, chatID: baseScope.owner.chatID, projectRoot: baseScope.projectRoot)
    }

    func height(_ message: Message) -> CGFloat {
        if message.id == "prod-a124" { return 380 }
        let index = Int(message.id.dropFirst(6)) ?? 0
        return message.role == .user ? 28 : CGFloat(36 + 9 * (index % 5))
    }

    func publish(requestID: UUID, count: Int = 100) throws {
        let source = UUID(), raw = Array(all.suffix(count)), nextFeed = ChatFeedRenderLogic.snapshot(from: raw)
        // Actual production sequence: existing publisher before canonical mutation,
        // completed stock load, then the newly rendered ordinary body.
        runtime.sourceChanged(baseScope: baseScope, previousRevision: sourceRevision, revision: source)
        sourceRevision = source
        runtime.finishPage(requestID: requestID, applied: true)
        let next = runtime.stageBody(scope: baseScope, sourceRevision: source,
            rawIDs: raw.map(\.id), displayedIDs: nextFeed.messages.map(\.id), ledger: ledger)
        publication = try requireQA(next)
        feed = nextFeed
    }
}

@MainActor
fileprivate struct ProductionLazyContent: View {
    let fixture: ProductionLazyFixture
    @State private var viewportHeight: CGFloat = 240
    var body: some View {
        let publication = fixture.publication, feed = fixture.feed
        ScrollViewReader { proxy in
            ScrollView {
                PassiveChatFeedSurface.makeStack(usesEagerStack: false, viewportHeight: viewportHeight,
                    capture: fixture.capture, boundOwner: nil, loadingIndicator: { EmptyView() }, rows: {
                        PassiveChatFeedSurface.makeRows(feed: feed, frameStamp: nil,
                            lazyPrepend: (registry: fixture.runtime.registry, stamp: publication.stamp),
                            confirmedChatID: { fixture.capture.chatID }, separator: { _ in Color.clear.frame(height: 1) },
                            row: { message, _ in ProductionLazyFixtureLeaf(id: message.id, height: fixture.height(message)) })
                        Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                    })
                    .background(PassiveChatRemountMarker(ledger: fixture.ledger, scope: fixture.remountScope,
                                                          onViewportTransition: fixture.onLazyViewportWake)
                        .allowsHitTesting(false).accessibilityHidden(true))
            }
            .chatScrollSpaceReporter()
            .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight,
                onUserScroll: { fixture.runtime.noteInteraction(expectedScope: publication.scope) }))
            .environment(\.passiveTextPoolOwnerID, fixture.baseScope.owner.windowID)
            .onChange(of: fixture.requestedID) { _, id in
                if let id {
                    fixture.explicitProxyCount += 1
                    proxy.scrollTo(id, anchor: .top)
                }
            }
            .onChange(of: publication.stamp) { _, _ in
                fixture.runtime.issueProxy(for: publication, proxy: { id, anchor in
                    fixture.nativeProxyCount += 1
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo(id, anchor: anchor) }
                })
            }
        }
    }
}
fileprivate struct QAMarker: NSViewRepresentable {
        let id: String

        func makeNSView(context: Context) -> NSTextField {
            let view = NSTextField(labelWithString: id)
            view.identifier = NSUserInterfaceItemIdentifier(qaMarkerPrefix + id)
            return view
        }

        func updateNSView(_ view: NSTextField, context: Context) {
            view.stringValue = id
            view.identifier = NSUserInterfaceItemIdentifier(qaMarkerPrefix + id)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
            guard let width = proposal.width, let height = proposal.height else { return nil }
            return CGSize(width: width, height: height)
        }
    }

/// Same actual NSHostingView and 320x240 content rect throughout the proof.
/// The real AppKit event loop delivers the genuine confirmation button click.
@MainActor
private final class Mount: NSObject {
    let host: NSView
    let window: NSWindow
    private let container: NSView
    private var confirmed = false

    init<V: View>(_ root: V) {
        let rect = NSRect(x: 0, y: 0, width: 320, height: 240)
        host = NSHostingView(rootView: root)
        host.frame = rect
        host.autoresizingMask = [.width, .height]
        container = NSView(frame: rect)
        container.addSubview(host)
        window = NSWindow(contentRect: rect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "myCoder — проверка видимости"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentView = container
        super.init()
        window.center()
    }

    @objc private func confirm(_ sender: NSButton) { confirmed = true }

    /// - Input: actual mounted synthetic chat content.
    /// - Output: a real button action or explicit timeout.
    /// - What: temporary sibling prompt, removed before measuring the unchanged host.
    /// - Dependencies: normal NSApplication event loop, NSButton, continuous clock.
    func waitForVisibleConfirmation() async throws {
        confirmed = false
        let overlay = NSView(frame: container.bounds)
        overlay.wantsLayer = true
        overlay.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let text = NSTextField(wrappingLabelWithString: "Видите тестовое окно? Нажмите кнопку для проверки настоящего ленивого чата.")
        text.alignment = .center
        text.frame = NSRect(x: 15, y: 130, width: 290, height: 70)
        let button = NSButton(title: "Вижу окно", target: self, action: #selector(confirm(_:)))
        button.bezelStyle = .rounded
        button.frame = NSRect(x: 75, y: 75, width: 170, height: 35)
        overlay.addSubview(text)
        overlay.addSubview(button)
        container.addSubview(overlay, positioned: .above, relativeTo: host)
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
        window.displayIfNeeded()
        qaLog("P01 bundled QA READY: ждём реальное нажатие «Вижу окно» (70 секунд)")
        defer { overlay.removeFromSuperview(); host.layoutSubtreeIfNeeded(); window.displayIfNeeded() }
        let deadline = ContinuousClock.now + .seconds(70)
        while !confirmed && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard confirmed else { throw QAFailure(message: "Не получено физическое нажатие «Вижу окно».") }
        window.ignoresMouseEvents = true
        qaLog("P01 bundled QA explicit native NSButton action")
    }

    /// Final status stays visible until the person closes this ordinary test window.
    func showResult(_ message: String) {
        window.ignoresMouseEvents = false
        let overlay = NSView(frame: container.bounds)
        overlay.wantsLayer = true
        overlay.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let output = NSTextField(wrappingLabelWithString: message)
        output.alignment = .center
        output.frame = NSRect(x: 12, y: 20, width: 296, height: 200)
        overlay.addSubview(output)
        container.addSubview(overlay, positioned: .above, relativeTo: host)
        window.displayIfNeeded()
    }
}


@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mount: Mount?
    private var task: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        task = Task { @MainActor in
            do {
                try await exerciseLazyResidentCoordinator()
                let result = "PASS: actual visible native viewport; 300-second deadline checked with injected time. Not real 300-second unloading."
                qaLog(result)
                mount?.showResult("Проверка видимости и срока прошла. 300 секунд проверены с подставленным временем, не реальной разгрузкой.")
            } catch {
                let result = "FAIL: \(error.localizedDescription)"
                qaLog(result)
                if let mount { mount.showResult(result) }
                else { NSApplication.shared.terminate(nil) }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    struct Geometry: Equatable {
        let rowID: String
        let rowTopInViewport: CGFloat
        let rowTopInDocument: CGFloat
        let offsetY: CGFloat
        let maxOffsetY: CGFloat
        let backingScale: CGFloat
        let rowVisible: Bool
    }
    func move(_ scroll: NSScrollView, from: CGFloat, to: CGFloat) throws {
        let doc = try requireQA(scroll.documentView)
        let clip = scroll.contentView
        try requireQA(doc.isFlipped == clip.isFlipped)
        let sign: CGFloat = doc.isFlipped ? 1 : -1
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + sign * (to - from)))
        scroll.reflectScrolledClipView(clip)
    }

    private enum Unsettled: Error { case geometry }

    func settled(_ mount: Mount, rowID: String,
                         matches: (Geometry) -> Bool) async throws -> Geometry {
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: Geometry?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let current = geometry(mount, rowID: rowID), matches(current) {
                if previous == current { return current }
                previous = current
            } else { previous = nil }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw Unsettled.geometry
    }

    func scrolls(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap { scrolls(in: $0) }
    }

    private func markers(in view: NSView, id: String) -> [NSView] {
        let own = view.identifier?.rawValue == qaMarkerPrefix + id ? [view] : []
        return own + view.subviews.flatMap { markers(in: $0, id: id) }
    }

    private func geometry(_ mount: Mount, rowID: String) -> Geometry? {
        let found = markers(in: mount.host, id: rowID)
        let native = scrolls(in: mount.host)
        guard found.count == 1, native.count == 1,
              let row = found.first, let scroll = native.first,
              row.window === mount.window, scroll.window === mount.window,
              row.enclosingScrollView === scroll, let doc = scroll.documentView,
              row.isDescendant(of: doc), row.bounds.height > 0, row.bounds.width > 0,
              doc.bounds.height > 0, scroll.contentView.bounds.height > 0 else { return nil }
        let clip = scroll.contentView
        let viewRect = doc.convert(clip.bounds, from: clip)
        let inDocument = row.convert(row.bounds, to: doc)
        let inClip = row.convert(row.bounds, to: clip)
        let offset = doc.isFlipped ? viewRect.minY - doc.bounds.minY : doc.bounds.maxY - viewRect.maxY
        let rowDocY = doc.isFlipped ? inDocument.minY - doc.bounds.minY : doc.bounds.maxY - inDocument.maxY
        let viewportY = clip.isFlipped ? inClip.minY - clip.bounds.minY : clip.bounds.maxY - inClip.maxY
        let max = ChatScrollMath.maxOffset(contentHeight: doc.bounds.height, viewportHeight: clip.bounds.height)
        let scale = mount.window.backingScaleFactor
        guard offset.isFinite, max.isFinite, rowDocY.isFinite, viewportY.isFinite, scale > 0 else { return nil }
        let overlap = inClip.intersection(clip.bounds)
        let visible = !row.isHiddenOrHasHiddenAncestor && !overlap.isNull
            && overlap.height > 0 && overlap.width > 0
        return Geometry(rowID: rowID, rowTopInViewport: viewportY, rowTopInDocument: rowDocY,
                        offsetY: offset, maxOffsetY: max, backingScale: scale, rowVisible: visible)
    }
    private func exerciseLazyResidentCoordinator() async throws {
        try requireQA(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try requireQA(!NSScreen.screens.isEmpty)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("p01-coordinator-\(UUID())")
        let db = DatabaseManager.createInMemory()
        try requireQA(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let session = "fixture-production-lazy"
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        let writes = UnexpectedWrites()
        let writer = StreamingMessageWriter(write: { _, _ in writes.record() })
        let store = MessageStore(streamingWriter: writer, bridge: bridge,
                                 initialRenderAppearance: (Color(red: 0, green: 0, blue: 0), false))
        store.currentSessionID = session
        let fixture = try ProductionLazyFixture(projectRoot: root.path, hydrationVisitID: store.partsHydrationVisitID)
        // Real navigator deliberately omits empty user previews. Give only
        // unloaded older users inert text, retaining an empty-prose resident60
        // so the real store cannot enter markdown/theme prewarming in this fixture.
        let olderUserIDs = fixture.all.prefix(240).filter { $0.role == .user }.map(\.id)
        let olderUsers = Set(olderUserIDs)
        try requireQA(olderUserIDs.count == 120)
        for item in fixture.all {
            let content = olderUsers.contains(item.id) ? "Synthetic older user \(item.id)" : ""
            try db.insertMessage(id: item.id, sessionId: session, role: item.role == .user ? "user" : "assistant",
                                 content: content, reasoning: item.role == .assistant ? "Synthetic \(item.id)" : nil, isFinished: true)
        }
        let coordinator = PassiveLazyStructuralPanelRuntime()
        fixture.onLazyViewportWake = { [weak coordinator, weak native = fixture.runtime, weak ledger = fixture.ledger] in
            guard let coordinator, let native, let ledger else { return }
            coordinator.observeIdleViewport(native: native, ledger: ledger)
        }
        var source = UUID(), sourceEvents = 0
        // Exact production source rule: every generic publisher revokes the
        // passive candidate, even when IDs and content happen to be unchanged.
        let subscription = store.objectWillChange.sink { _ in
            MainActor.assumeIsolated {
                source = UUID()
                sourceEvents += 1
                coordinator.discard(native: fixture.runtime)
            }
        }
        defer { subscription.cancel(); coordinator.discard(native: fixture.runtime); fixture.runtime.suspend() }
        // Use the unchanged ordinary opening. No special lazy opt-in or
        // suppression of the asynchronous navigator publisher.
        store.loadFromDatabase(sessionId: session, limit: ChatWindowLogic.initialTail, deferNavigator: true)
        try requireQA(fixture.baseScope.hydrationVisitID == store.partsHydrationVisitID)
        let raw = store.messages, rawIDs = raw.map(\.id), canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let canonicalIDs = canonical.messages.map(\.id)
        let generation = try requireQA(db.startupReadReceipt)
        try requireQA(raw.count == 60 && canonical.count == 60 && bridge.messageCount(sessionId: session) == 300 && !store.visibleUsesEagerFeedStack)
        let originalRevision = source
        let original = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: originalRevision,
            rawIDs: rawIDs, displayedIDs: canonicalIDs, ledger: fixture.ledger)
        fixture.publication = try requireQA(original)
        fixture.feed = canonical
        try requireQA(coordinator.recordPublication(fixture.publication))
        let beforeNavigatorEvents = sourceEvents
        let mount = Mount(ProductionLazyContent(fixture: fixture))
        self.mount = mount
        let scrollBridge = ChatScrollBridge.shared
        scrollBridge.detach()
        defer { scrollBridge.detach() }
        try await mount.waitForVisibleConfirmation()
        // Never cancel or suppress the actual navigator task. Its real source
        // publication revokes even the recorded old canonical publication.
        let navigatorDeadline = ContinuousClock.now + .seconds(5)
        while !store.passiveLocalNavigatorReady && ContinuousClock.now < navigatorDeadline {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(8))
        }
        try requireQA(store.passiveLocalNavigatorReady && sourceEvents > beforeNavigatorEvents)
        try requireQA(store.presentedNavigatorIndex.map(\.id) == olderUserIDs)
        try requireQA(store.presentedNavigatorIndex.map(\.ordinal) == Array(1...120))
        try requireQA(source != originalRevision && !coordinator.hasState && coordinator.window == nil && coordinator.desired == nil)
        try requireQA(store.messages.map(\.id) == rawIDs)
        try requireQA(store.messages.map(\.content) == raw.map(\.content))
        try requireQA(store.messages.map(\.role) == raw.map(\.role))
        try requireQA(store.messages.map(\.reasoning) == raw.map(\.reasoning))
        // New current body, after the real generic publisher; not resealing the
        // old opening proof. The actual post-settle path uses a new typed SQL span.
        let settledSource = source
        let current = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: settledSource,
            rawIDs: rawIDs, displayedIDs: canonicalIDs, ledger: fixture.ledger)
        fixture.publication = try requireQA(current)
        try requireQA(coordinator.recordPublication(fixture.publication))
        let last = try requireQA(canonicalIDs.last)
        let first = try await settled(mount, rowID: last) { $0.rowVisible }
        let scroll = try requireQA(scrolls(in: mount.host).first)
        let pixel = 1 / first.backingScale
        try move(scroll, from: first.offsetY, to: first.maxOffsetY)
        _ = try await settled(mount, rowID: last) { $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel }
        let lastNative = try requireQA(fixture.runtime.registry.sample(rowID: last, stamp: fixture.publication.stamp, ledger: fixture.ledger))
        try requireQA(lastNative.isAtPhysicalBottom && source == settledSource)
        // Exact input authority exists even before a read/candidate. Use the
        // actual fixture window and current owner; no OS event is synthesized.
        let inputScope = PassiveStructuralPanelRuntime.Scope(owner: fixture.baseScope.owner,
            projectRoot: root.path, hydrationVisitID: store.partsHydrationVisitID)
        let inputOwner = PassiveStructuralPanelRuntime()
        inputOwner.enter(inputScope)
        let localInput = coordinator.localInputScroll(currentScope: inputOwner.scope, currentChatID: store.currentSessionID,
            currentRoot: root.path, currentVisit: store.partsHydrationVisitID, ledger: fixture.ledger, eventWindow: mount.window)
        try requireQA(localInput === scroll && !coordinator.hasState && !coordinator.hasPendingRead)
        let staleScope = PassiveStructuralPanelRuntime.Scope(owner: fixture.baseScope.owner,
            projectRoot: root.path, hydrationVisitID: UUID())
        try requireQA(coordinator.localInputScroll(currentScope: staleScope, currentChatID: store.currentSessionID,
            currentRoot: root.path, currentVisit: store.partsHydrationVisitID, ledger: fixture.ledger, eventWindow: mount.window) == nil)
        try requireQA(coordinator.localInputScroll(currentScope: inputOwner.scope, currentChatID: store.currentSessionID,
            currentRoot: root.path, currentVisit: store.partsHydrationVisitID, ledger: fixture.ledger, eventWindow: nil) == nil)
        // The actual call site marks this existing passive owner interacted
        // before event delivery. Isolate that veto from the positive no-input fixture.
        inputOwner.noteInteraction()
        try requireQA(inputOwner.interacted)
        let captured = try requireQA(PassiveStructuralSpanReceipt.capture(raw: store.messages, displayed: canonical,
            owner: fixture.baseScope.owner, projectRoot: root.path, revision: settledSource, protectedIDs: []))
        let spanValue = try db.readBoundedLocalDisplayTail(sessionID: session, expectedGeneration: generation)
        let span = try requireQA(spanValue)
        let currentReceipt = try requireQA(PassiveStructuralSpanReceipt.validateCanonicalTailSpan(span: span, requested: captured, current: captured))
        let settledEvidence = try requireQA(PassiveChatPresentationWindow.Evidence.validated(receipt: currentReceipt,
            canonical: canonical, owner: fixture.baseScope.owner, projectRoot: root.path, sourceRevision: settledSource,
            protectedDisplayIDs: [], confirmedBottom: lastNative.isAtPhysicalBottom, searchingOrSeeking: false))
        let nextWindow = PassiveChatPresentationWindow(canonical: canonical, evidence: settledEvidence)
        let installedSettled = coordinator.installCandidate(window: nextWindow, sourceRevision: settledSource,
            scope: fixture.baseScope, rawIDs: rawIDs, hiddenRawIDs: currentReceipt.hiddenRawIDs, bridge: bridge, generation: generation)
        try requireQA(installedSettled)
        let trimID = try requireQA(coordinator.beginTrim(native: fixture.runtime, ledger: fixture.ledger))
        try requireQA(coordinator.trimID == trimID && coordinator.window?.presentedIDs.count == 20)
        let trimPrepared = coordinator.prepareBody(native: fixture.runtime, ledger: fixture.ledger)
        try requireQA(trimPrepared)
        let shortened = try requireQA(coordinator.window)
        let projected = shortened.presentation(canonical: canonical, owner: fixture.baseScope.owner)
        let projectedPub = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: settledSource,
            rawIDs: rawIDs, displayedIDs: projected.messages.map(\.id), ledger: fixture.ledger, structuralWindow: shortened)
        fixture.publication = try requireQA(projectedPub)
        fixture.feed = projected
        try requireQA(coordinator.recordPublication(fixture.publication))
        _ = try await settled(mount, rowID: last) { $0.rowVisible }
        try requireQA(coordinator.acknowledgeTrim(publication: fixture.publication, native: fixture.runtime, ledger: fixture.ledger) == .confirmed)
        try requireQA(coordinator.acknowledged == fixture.publication && coordinator.hasHiddenRows && !coordinator.isTransitionPending)
        // Real reader position before/after a vetoed unissued reveal: old
        // acknowledged suffix must stay, not jump to full canonical on input.
        let anchorID = "prod-u141"
        fixture.requestedID = anchorID
        let aligned = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport) < pixel }
        try move(scroll, from: aligned.offsetY, to: aligned.offsetY + 8)
        let old = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport + 8) < pixel }
        let vetoed = coordinator.beginReveal(native: fixture.runtime, onCompletion: { _, _ in })
        try requireQA(vetoed)
        try move(scroll, from: old.offsetY, to: old.offsetY + pixel)
        let canPublishMoved = coordinator.prepareBody(native: fixture.runtime, ledger: fixture.ledger)
        try requireQA(!canPublishMoved)
        let retained = coordinator.cancelUnissuedReveal(native: fixture.runtime)
        try requireQA(retained && coordinator.window?.revision == shortened.revision && coordinator.hasHiddenRows)
        try requireQA(coordinator.acknowledged == fixture.publication && fixture.feed.count == 20)
        let moved = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.offsetY - old.offsetY - pixel) < 0.01 }
        try move(scroll, from: moved.offsetY, to: old.offsetY)
        _ = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport - old.rowTopInViewport) < pixel }
        var completedReveal = false
        let reverse = coordinator.beginReveal(native: fixture.runtime, onCompletion: { id, accepted in
            completedReveal = coordinator.finishReveal(id: id, accepted: accepted)
        })
        try requireQA(reverse)
        let reversePrepared = coordinator.prepareBody(native: fixture.runtime, ledger: fixture.ledger)
        try requireQA(reversePrepared)
        let expanded = try requireQA(coordinator.window)
        let expandedFeed = expanded.presentation(canonical: canonical, owner: fixture.baseScope.owner)
        let expandedPub = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: settledSource,
            rawIDs: rawIDs, displayedIDs: expandedFeed.messages.map(\.id), ledger: fixture.ledger, structuralWindow: expanded)
        fixture.publication = try requireQA(expandedPub)
        fixture.feed = expandedFeed
        try requireQA(coordinator.recordPublication(fixture.publication))
        let final = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport - old.rowTopInViewport) < pixel }
        let revealDeadline = ContinuousClock.now + .milliseconds(650)
        while !completedReveal && ContinuousClock.now < revealDeadline { try await Task.sleep(for: .milliseconds(8)) }
        try requireQA(completedReveal && coordinator.acknowledged == fixture.publication && !coordinator.isTransitionPending)
        try requireQA(expandedFeed.count == 22 && fixture.nativeProxyCount == 1 && source == settledSource)
        try requireQA(store.messages.map(\.id) == rawIDs && bridge.messageCount(sessionId: session) == 300)
        try await provePositiveIdleDeadline(fixture, coordinator: coordinator, bridge: bridge,
                                            mount: mount, sourceRevision: settledSource, expanded: expanded)
        // Update one older *unloaded synthetic* user preview, then the actual
        // existing navigator refresh emits its generic publisher. Raw resident
        // content and IDs stay unchanged; the acknowledged window must revoke.
        try db.insertMessage(id: "prod-u0", sessionId: session, role: "user", content: "Synthetic navigator preview changed")
        let beforeRefresh = sourceEvents
        store.refreshNavigatorIndex(sessionId: session)
        try requireQA(sourceEvents > beforeRefresh && source != settledSource)
        try requireQA(!coordinator.hasState && coordinator.window == nil && coordinator.desired == nil)
        try requireQA(!coordinator.hasRevealedIdleRows && coordinator.idleObservation.current == nil)
        try requireQA(coordinator.idleDeadline.request == nil && coordinator.idleDeadline.armed == nil)
        try requireQA(store.messages.map(\.id) == rawIDs && store.messages.map(\.content) == raw.map(\.content))
        try requireQA(store.messages.map(\.role) == raw.map(\.role))
        try requireQA(store.messages.map(\.reasoning) == raw.map(\.reasoning))
        try requireQA(bridge.messageCount(sessionId: session) == 300)
        try requireQA(db.startupReadReceipt == generation && !FileManager.default.fileExists(atPath: root.path))
        try requireQA(writes.total == 0)
        print("P01 coordinator actual sourceEvents=\(sourceEvents - beforeNavigatorEvents) refreshRevoked=\(!coordinator.hasState) raw=\(rawIDs.count) shown=\(expandedFeed.count) anchor=\(old.rowTopInViewport)→\(final.rowTopInViewport)")
    }
    /// Opt-in only: this test is allowed to display the synthetic non-key
    /// window. Actual registry visibility is mandatory; time alone is injected.
    private func provePositiveIdleDeadline(
        _ fixture: ProductionLazyFixture, coordinator: PassiveLazyStructuralPanelRuntime,
        bridge: DatabaseBridge, mount: Mount, sourceRevision: UUID, expanded: PassiveChatPresentationWindow
    ) async throws {
        let earlier = try requireQA(expanded.presentedIDs.first)
        let stamp = fixture.publication.stamp
        let lease = try requireQA(fixture.ledger.activeLease)
        let scroll = try requireQA(fixture.ledger.currentLazyNativeScroll(lease: lease))
        coordinator.noteIdleInput()
        try await moveReader(fixture, coordinator: coordinator, mount: mount, lease: lease,
                             destination: .top, stage: "initial-top")
        _ = try await settled(mount, rowID: earlier) { $0.rowVisible }
        let seen = try await waitPositiveIdleObservation(fixture, coordinator: coordinator, mount: mount,
            stage: "earlier-row", earlier: earlier) {
            $0.observedGroups.contains(earlier) && !$0.viewport.isAtPhysicalBottom
        }
        try requireQA(seen.encounteredGroups.contains(earlier))
        try requireQA(seen.viewport.observedVisibleIDs.contains(Data(earlier.utf8)))
        coordinator.noteIdleInput()
        try await moveReader(fixture, coordinator: coordinator, mount: mount, lease: lease,
                             destination: .bottom, stage: "initial-bottom")
        let bottom = try await waitPositiveIdleObservation(fixture, coordinator: coordinator, mount: mount,
            stage: "bottom", earlier: earlier) {
            $0.mayCheckDeadline
        }
        try requireQA(bottom.viewport.stamp == stamp && bottom.viewport.lease == lease)
        try requireQA(bottom.encounteredGroups.contains(earlier) && bottom.viewport.isAtPhysicalBottom)
        let source = PassiveVisualHistorySource(sceneID: fixture.baseScope.owner.windowID, bridge: bridge)
        let scope = PassiveVisualHistoryScope(owner: fixture.baseScope.owner, projectRoot: fixture.baseScope.projectRoot,
            sessionDirectory: fixture.baseScope.projectRoot, hydrationVisitID: fixture.baseScope.hydrationVisitID,
            sourceRevision: sourceRevision)
        let state = coordinator.idleDeadline
        let request = try requireQA(state.prepare(observation: bottom, source: source, scope: scope))
        let opening = try requireQA(try source.open(scope: scope))
        let start = ContinuousClock.now
        let ticket = try requireQA(state.arm(request, opening: opening, current: bottom, now: start))
        try requireQA(ticket.due == start + .seconds(300))
        coordinator.observeIdleViewport(native: fixture.runtime, ledger: fixture.ledger)
        let at299 = try requireQA(coordinator.idleObservation.current)
        try requireQA(at299 == bottom && state.request?.id == request.id
            && state.armed?.ticket == ticket && state.verified == nil)
        try requireQA(state.verify(wakeID: ticket.id, current: at299, source: source, scope: scope,
            now: start + .seconds(299)) == nil)
        try requireQA(state.armed?.ticket == ticket && state.verified == nil)
        qaLog("P01 old ticket still armed at injected 299 seconds")
        // After arming there must be no bounded movement/retries. Move exactly
        // one physical pixel away from the *actual* bottom position and return
        // once, without a suspension that would fabricate an intervening visit.
        let beforeMove = try requireQA(fixture.ledger.currentLazyViewport(lease: lease))
        let pixel = 1 / beforeMove.sample.scale
        try requireQA(fixture.ledger.currentLazyNativeScroll(lease: lease) === scroll)
        try requireQA(beforeMove.sample.isAtPhysicalBottom && beforeMove.epoch == bottom.viewport.viewportEpoch
            && beforeMove.sample.isWindowVisibleOnScreen && beforeMove.sample.offsetY >= pixel)
        let originalOffset = beforeMove.sample.offsetY
        try move(scroll, from: originalOffset, to: originalOffset - pixel)
        let away = try requireQA(fixture.ledger.currentLazyViewport(lease: lease))
        try requireQA(!away.sample.isAtPhysicalBottom && away.epoch != beforeMove.epoch)
        try requireQA(abs(originalOffset - away.sample.offsetY - pixel) < 0.01
            && away.sample.maxOffsetY == beforeMove.sample.maxOffsetY
            && away.sample.documentBounds == beforeMove.sample.documentBounds
            && away.sample.mapping == beforeMove.sample.mapping && away.sample.lease == beforeMove.sample.lease
            && away.sample.scale == beforeMove.sample.scale)
        try move(scroll, from: away.sample.offsetY, to: originalOffset)
        let returnedNative = fixture.ledger.currentLazyViewport(lease: lease)
        coordinator.observeIdleViewport(native: fixture.runtime, ledger: fixture.ledger)
        let returnedObservation = coordinator.idleObservation.current
        let revokedBeforeVerification = state.armed == nil
        // Old rejection is checked even when the visibility/tracker proof
        // disappeared. A missing observation must never resurrect this ticket.
        let rejected = state.verify(wakeID: ticket.id, current: returnedObservation,
            source: source, scope: scope, now: start + .seconds(300)) == nil
        try requireQA(rejected && revokedBeforeVerification && state.armed == nil && state.verified == nil)
        logPositiveStage(stage: "old-ticket-rejected", earlier: earlier,
                         previousEpoch: bottom.viewport.viewportEpoch, observation: returnedObservation)
        let returned = try requireQA(returnedNative)
        try requireQA(returned.sample == beforeMove.sample && returned.epoch != beforeMove.epoch)

        // The fresh positive case has its own real encounter, followed by a
        // bounded bottom approach. We do not carry the old ticket or invent
        // visibility/encounter evidence if geometry was briefly unavailable.
        coordinator.noteIdleInput()
        try await moveReader(fixture, coordinator: coordinator, mount: mount, lease: lease,
                             destination: .top, stage: "fresh-top")
        _ = try await settled(mount, rowID: earlier) { $0.rowVisible }
        let freshSeen = try await waitPositiveIdleObservation(fixture, coordinator: coordinator, mount: mount,
            stage: "fresh-earlier-row", earlier: earlier) {
            $0.observedGroups.contains(earlier) && !$0.viewport.isAtPhysicalBottom
        }
        try requireQA(freshSeen.encounteredGroups.contains(earlier)
            && freshSeen.viewport.observedVisibleIDs.contains(Data(earlier.utf8)))
        coordinator.noteIdleInput()
        try await moveReader(fixture, coordinator: coordinator, mount: mount, lease: lease,
                             destination: .bottom, stage: "fresh-bottom")
        let freshBottom = try await waitPositiveIdleObservation(fixture, coordinator: coordinator, mount: mount,
            stage: "fresh-deadline", earlier: earlier) { $0.mayCheckDeadline }
        try requireQA(freshBottom.viewport.stamp == stamp && freshBottom.viewport.lease == lease
            && freshBottom.encounteredGroups.contains(earlier) && freshBottom.viewport.isAtPhysicalBottom)
        try verifyFreshPositiveDeadline(fixture, coordinator: coordinator, source: source, scope: scope,
                                        observation: freshBottom, earlier: earlier, now: ContinuousClock.now)
        coordinator.noteIdleInput()
        try requireQA(state.armed == nil && state.verified == nil && coordinator.idleObservation.current == nil)
    }

    private enum ReaderEnd { case top, bottom }

    /// Fixture-only reader movement, never a production scroll or timer command.
    /// The LazyVStack can revise its native extent as more rows are realized.
    /// Every step consumes a freshly observed *positive* production receipt
    /// and moves at most half the actual viewport; no step follows a ticket.
    private func moveReader(_ fixture: ProductionLazyFixture, coordinator: PassiveLazyStructuralPanelRuntime,
                            mount: Mount, lease: PassiveChatRemountLedger.Lease,
                            destination: ReaderEnd, stage: String) async throws {
        let publication = fixture.publication
        let limit = ContinuousClock.now + .seconds(12)
        var moves = 0
        var lastIssuedEpoch: UInt64?
        let exactScroll = try requireQA(fixture.ledger.currentLazyNativeScroll(lease: lease))
        while ContinuousClock.now < limit && moves < 128 {
            try requireQA(coordinator.idleDeadline.request == nil && coordinator.idleDeadline.armed == nil
                && coordinator.idleDeadline.verified == nil)
            try requireQA(fixture.publication == publication && coordinator.acknowledged == publication
                && fixture.ledger.activeLease == lease)
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            coordinator.observeIdleViewport(native: fixture.runtime, ledger: fixture.ledger)
            guard let observation = coordinator.idleObservation.current,
                  observation.viewport.stamp == publication.stamp, observation.viewport.lease == lease,
                  let viewport = fixture.ledger.currentLazyViewport(lease: lease),
                  viewport.epoch == observation.viewport.viewportEpoch,
                  viewport.sample.mapping == observation.viewport.mapping,
                  viewport.sample.isWindowVisibleOnScreen,
                  let scroll = fixture.ledger.currentLazyNativeScroll(lease: lease), scroll === exactScroll else {
                // No guessed geometry and no movement without positive evidence.
                try await Task.sleep(for: .milliseconds(12))
                continue
            }
            let sample = viewport.sample
            let pixel = 1 / sample.scale
            let target: CGFloat
            let reached: Bool
            switch destination {
            case .top:
                target = 0
                reached = sample.offsetY < pixel
            case .bottom:
                target = sample.maxOffsetY // remeasure after each lazy realization
                reached = observation.viewport.isAtPhysicalBottom && sample.isAtPhysicalBottom
            }
            if reached {
                qaLog("P01 bounded reader stage=\(stage) moves=\(moves) offset=\(sample.offsetY) max=\(sample.maxOffsetY) epoch=\(viewport.epoch)")
                return
            }
            // Do not issue another movement on the same unchanged native epoch.
            guard lastIssuedEpoch != viewport.epoch else {
                try await Task.sleep(for: .milliseconds(12))
                continue
            }
            let distance = target - sample.offsetY
            let cap = sample.clipBounds.height / 2
            let step = min(abs(distance), cap)
            try requireQA(step + 0.000_001 >= pixel && cap.isFinite)
            let next = sample.offsetY + (distance > 0 ? step : -step)
            try move(scroll, from: sample.offsetY, to: next)
            lastIssuedEpoch = viewport.epoch
            moves += 1
            try await Task.sleep(for: .milliseconds(12))
        }
        logPositiveStage(stage: stage, earlier: publication.displayedIDs.first ?? "",
                         previousEpoch: nil, observation: coordinator.idleObservation.current)
        throw QAFailure(message: "Нет положительного пути прокрутки на этапе \(stage), движений \(moves)")
    }

    private func verifyFreshPositiveDeadline(_ fixture: ProductionLazyFixture,
                                             coordinator: PassiveLazyStructuralPanelRuntime,
                                             source: PassiveVisualHistorySource, scope: PassiveVisualHistoryScope,
                                             observation: PassiveLazyIdleEncounterTracker.Observation,
                                             earlier: String, now: ContinuousClock.Instant) throws {
        let state = coordinator.idleDeadline
        let request = try requireQA(state.prepare(observation: observation, source: source, scope: scope))
        let opening = try requireQA(try source.open(scope: scope))
        let ticket = try requireQA(state.arm(request, opening: opening, current: observation, now: now))
        try requireQA(ticket.due == now + .seconds(300))
        coordinator.observeIdleViewport(native: fixture.runtime, ledger: fixture.ledger)
        let before = try requireQA(coordinator.idleObservation.current)
        try requireQA(before == observation && state.request?.id == request.id
            && state.armed?.ticket == ticket && state.verified == nil)
        try requireQA(state.verify(wakeID: ticket.id, current: before, source: source, scope: scope,
            now: now + .seconds(299)) == nil)
        try requireQA(state.armed?.ticket == ticket && state.verified == nil)
        coordinator.observeIdleViewport(native: fixture.runtime, ledger: fixture.ledger)
        let atDue = try requireQA(coordinator.idleObservation.current)
        let verified = try requireQA(state.verify(wakeID: ticket.id, current: atDue, source: source, scope: scope,
            now: now + .seconds(300)))
        try requireQA(verified.groups == [earlier] && state.verified != nil)
        try requireQA(state.verify(wakeID: ticket.id, current: atDue, source: source, scope: scope,
            now: now + .seconds(301)) == nil)
    }

    private func waitPositiveIdleObservation(_ fixture: ProductionLazyFixture,
                                              coordinator: PassiveLazyStructuralPanelRuntime,
                                              mount: Mount, stage: String, earlier: String,
                                              previousEpoch: UInt64? = nil,
                                              matches: (PassiveLazyIdleEncounterTracker.Observation) -> Bool)
        async throws -> PassiveLazyIdleEncounterTracker.Observation {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            coordinator.observeIdleViewport(native: fixture.runtime, ledger: fixture.ledger)
            if let observation = coordinator.idleObservation.current, matches(observation) {
                logPositiveStage(stage: stage, earlier: earlier, previousEpoch: previousEpoch, observation: observation)
                return observation
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        let lease = fixture.ledger.activeLease
        let viewport = lease.flatMap { fixture.ledger.currentLazyViewport(lease: $0) }
        let receipt = fixture.runtime.registry.observedViewportReceipt(stamp: fixture.publication.stamp,
            presentedIDs: fixture.publication.displayedIDs, ledger: fixture.ledger)
        qaLog("P01 no proof: visible=\(mount.window.isVisible) occlusion=\(mount.window.occlusionState.contains(.visible)) key=\(mount.window.isKeyWindow) lease=\(lease != nil) viewport=\(viewport != nil) viewportVisible=\(viewport?.sample.isWindowVisibleOnScreen == true) receipt=\(receipt != nil) observation=\(coordinator.idleObservation.current != nil)")
        if let sample = viewport?.sample {
            qaLog("P01 native scalar stage=\(stage) offset=\(sample.offsetY) max=\(sample.maxOffsetY) scale=\(sample.scale) epoch=\(viewport?.epoch ?? 0)")
        }
        logPositiveStage(stage: stage, earlier: earlier, previousEpoch: previousEpoch,
                         observation: coordinator.idleObservation.current)
        throw QAFailure(message: "Нет положительного доказательства в этапе \(stage)")
    }

    /// Every identifier here belongs to the hardcoded synthetic fixture only.
    private func logPositiveStage(stage: String, earlier: String, previousEpoch: UInt64?,
                                  observation: PassiveLazyIdleEncounterTracker.Observation?) {
        guard let observation else {
            qaLog("P01 predicate stage=\(stage) earlier=\(earlier) observation=nil")
            return
        }
        let visible = observation.viewport.observedVisibleIDs.compactMap {
            String(data: $0, encoding: .utf8)
        }.sorted()
        let eligible = observation.eligibleGroups.sorted()
        let observed = observation.observedGroups.sorted()
        let encountered = observation.encounteredGroups.sorted()
        qaLog("P01 predicate stage=\(stage) earlier=\(earlier) bottom=\(observation.viewport.isAtPhysicalBottom) scrollable=\(observation.viewport.isScrollable) mayCheck=\(observation.mayCheckDeadline) epoch=\(observation.viewport.viewportEpoch) previousEpoch=\(previousEpoch.map { String($0) } ?? "nil")")
        qaLog("P01 predicate stage=\(stage) observedEmpty=\(observation.observedGroups.isEmpty) encounteredEligible=\(!observation.encounteredGroups.intersection(observation.eligibleGroups).isEmpty) visible=\(visible) eligible=\(eligible) observed=\(observed) encountered=\(encountered)")
    }


}

@main
private struct PassiveLazyViewportQAApp {
    @MainActor
    static func main() {
        guard CommandLine.arguments.contains("--synthetic-passive-lazy-viewport") else { return }
        setenv("MIMO_TEST_MODE", "1", 1)
        let app = NSApplication.shared
        guard app.activationPolicy() != .prohibited || app.setActivationPolicy(.regular) else {
            qaLog("FAIL: standalone QA process cannot acquire regular AppKit activation policy")
            return
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        qaLog("P01 bundled QA entering NSApplication.run")
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
