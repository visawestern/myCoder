import AppKit
import Foundation
import Observation
import SQLite
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// The actual display-only history controller, ordinary lazy feed and its own
/// native reader. This deliberately avoids AppState, providers, user profile,
/// OS event posting, and the separate read-only history browser.
@MainActor
@Observable
fileprivate final class JoinedLatestTenFixture {
    let database: DatabaseManager
    let store: MessageStore
    let bridge: ChatScrollBridge
    let handle: PassiveChatScrollHandle
    let nativeOwner = NSObject()
    let runtime: PassiveLazyPrependRuntime
    let ledger: PassiveChatRemountLedger
    let history: OrdinaryInlineHistory
    let request: PassiveInlineHistoryRequest
    let publication: PassiveLazyPrependRuntime.Publication
    let services: AppUIServices
    let textLease: PassiveTextPoolSceneLease
    let raw: [Message]
    let expected: [String]
    let capture: PassiveChatDisplayCapture

    struct ReadingJump: Equatable {
        let id: String
        let anchor: UnitPoint
        let token = UUID()
    }

    var readingJump: ReadingJump?
    @ObservationIgnored var proxyCount = 0

    static let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPQTTkBAAIbAVr5wGV1AAAAAElFTkSuQmCC"

    init(includeParts: Bool = false) throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("joined-latest-ten-\(UUID())")
        let chat = "joined-latest-ten"
        try db.insertProject(id: "fixture", name: "Synthetic", path: root.path)
        try db.insertSession(id: chat, projectId: "fixture", title: "Saved", directory: root.path)
        try db.inTransaction {
            try db.insertMessage(id: "earlier", sessionId: chat, role: "assistant", content: "Earlier unanchored")
            for index in 0..<13 {
                let user = "u\(index)"
                try db.insertMessage(id: user, sessionId: chat, role: "user", content: "Saved question \(index)")
                let replies = index == 12 ? 80 : (index == 10 ? 0 : 2)
                for reply in 0..<replies {
                    try db.insertMessage(id: "\(user)-a\(reply)", sessionId: chat, role: "assistant",
                        content: index == 8 && reply == 1 ? "Synthetic failure" : "Saved answer \(index) \(reply)",
                        metadata: index == 9 && reply == 1 ? "{\"wasInterrupted\":true}" : nil,
                        isFinished: !(index == 12 && reply == 79))
                }
            }
            if includeParts {
                // A logical tool call ID may repeat in different messages. One
                // belongs to the latest ten, the other to an earlier request.
                for index in [1, 6] {
                    let id = "u\(index)-a0"
                    try db.insertMessagePart(id: "\(id)-reason", messageId: id, type: "reasoning",
                        content: "Reason \(id)", sequenceOrder: 0)
                    try db.insertMessagePart(id: "\(id)-text", messageId: id, type: "text",
                        content: "Saved answer \(index) 0", sequenceOrder: 1)
                    try db.insertMessagePart(id: "\(id)-context", messageId: id, type: "compiled_context",
                        content: "Context \(id)", sequenceOrder: 2)
                    try db.insertMessagePart(id: "\(id)-image", messageId: id, type: "image",
                        content: "image/png|\(Self.png)", sequenceOrder: 3)
                    try db.insertMessagePart(id: "\(id)-tool", messageId: id, type: "tool_call",
                        toolName: "read_file", toolArgs: "{\"fixture\":\"\(id)\"}", toolResult: "Output \(id)",
                        toolCallId: "shared-call", sequenceOrder: 4)
                }
            }
            try sql.execute("UPDATE messages SET created_at = rowid")
        }
        let records = try db.getMessagesBySession(sessionId: chat)
        try #require(records.count == 116)
        expected = records.suffix(106).map(\.id)
        let databaseBridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        try sql.execute("PRAGMA query_only = ON")
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic writer") })
        let store = MessageStore(streamingWriter: writer, bridge: databaseBridge,
            initialRenderAppearance: (.black, true))
        try loadSyntheticLatestTenHistory(store: store, db: db, sessionID: chat, unfinishedID: "u12-a79")
        store.loadedSessionID = chat
        let raw = store.messages
        self.raw = raw
        try #require(raw.count == 60 && !store.visibleUsesEagerFeedStack)
        self.store = store
        database = db

        let services = AppUIServices()
        self.services = services
        let lease = services.textViewPool.createSceneLease()
        textLease = lease
        let owner = ChatTurnDisplayPolicy.Owner(windowID: lease.ownerID, chatID: chat, displayGeneration: UUID())
        let revision = UUID()
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: root.path, sessionDirectory: root.path,
            hydrationVisitID: store.partsHydrationVisitID, sourceRevision: revision)
        capture = .init(chatID: chat, projectRoot: root.path)
        let runtime = PassiveLazyPrependRuntime(), ledger = PassiveChatRemountLedger()
        self.runtime = runtime
        self.ledger = ledger
        let canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let publication = try #require(runtime.stageBody(scope: .init(owner: owner,
            projectRoot: root.path, hydrationVisitID: store.partsHydrationVisitID), sourceRevision: revision,
            rawIDs: raw.map(\.id), displayedIDs: canonical.messages.map(\.id), ledger: ledger))
        self.publication = publication
        let holder = WorkspacePassiveVisualHistoryPresentation(ownerID: lease.ownerID, bridge: databaseBridge)
        let source = try #require(holder.source(sceneID: lease.ownerID, bridge: databaseBridge))
        let start = try #require(store.visibleWindowStart)
        request = .init(holder: holder, capture: .init(source: source, scope: scope, bridge: databaseBridge,
            rawKeys: PassiveVisualHistorySource.residentKeys(raw), windowStart: start, nativeStamp: publication.stamp,
            witness: nil), includePreviewText: false)
        let scrollBridge = ChatScrollBridge.workspace()
        bridge = scrollBridge
        let history = OrdinaryInlineHistory()
        self.history = history
        handle = try #require(history.handle(scene: lease.ownerID, bridge: scrollBridge))
    }

    var scope: PassiveVisualHistoryScope { request.capture.scope }
    var remount: PassiveChatRemountLedger.Scope? {
        .init(sceneID: scope.owner.windowID, chatID: scope.owner.chatID, projectRoot: scope.projectRoot)
    }

    func current() -> Bool {
        let capture = request.capture
        return store.currentSessionID == scope.owner.chatID && store.loadedSessionID == scope.owner.chatID
            && store.partsHydrationVisitID == scope.hydrationVisitID
            && store.visibleWindowStart == capture.windowStart && store.hasMoreMessages && !store.hasNewerMessages
            && PassiveVisualHistorySource.residentKeys(store.messages) == capture.rawKeys
            && runtime.registry.stamp == publication.stamp
    }

    func requestOlder() {
        history.requestPage(runtime: runtime, ledger: ledger, bridge: bridge, isCurrent: current)
    }

    func joinedRows() -> OrdinaryInlineRows? {
        guard let page = history.page(stamp: publication.stamp), current() else { return nil }
        let markers = Dictionary(uniqueKeysWithValues: page.entries.map { ($0.row.messageID, $0) })
        return .init(feed: ChatFeedRenderLogic.snapshot(from: history.rows + store.messages), markers: markers,
            stamp: page.previewStamp, registry: history.transaction.previewRegistry,
            hydration: history.hydration(for: page, isCurrent: current))
    }

    func row(_ message: Message, pair: Int?, inline: OrdinaryInlineRows?) -> MessageRow {
        MessageRow(message: message, projectRoot: scope.projectRoot,
            sessionID: scope.owner.chatID, pairIndex: pair, theme: .paper,
            partsHydration: inline?.markers[message.id] != nil ? inline?.hydration : nil)
    }
}

@MainActor
private struct JoinedLatestTenContent: SwiftUI.View {
    let fixture: JoinedLatestTenFixture
    @State private var viewportHeight: CGFloat = 0

    var body: some SwiftUI.View {
        let page = fixture.history.page(stamp: fixture.publication.stamp)
        let inline = fixture.joinedRows()
        let feed = inline?.feed ?? ChatFeedRenderLogic.snapshot(from: fixture.store.messages)
        return ScrollViewReader { proxy in
            ChatScrollPresentationMount { mountID in
                let callbacks = ChatScrollPresentationCallbacks(sceneID: fixture.scope.owner.windowID,
                    owner: fixture.nativeOwner, mountID: mountID, workspaceBridge: fixture.bridge,
                    anchorJumper: { _, _ in }, onScroll: { _ in }, onGeometryChange: {})
                return PassiveChatScrollRoot.make(presentation: callbacks, ledger: fixture.ledger, scope: fixture.remount,
                    geometryStamp: nil, revealController: nil, viewportHeight: $viewportHeight,
                    allowsInitialTailPlacement: fixture.readingJump == nil,
                    viewportTransition: {
                        guard let page else { return nil }
                        return { fixture.history.transaction.layoutChanged(pageID: page.id) }
                    },
                    onUserScroll: { fixture.history.interrupt() }, onUserScrollSettled: nil) {
                        PassiveChatFeedSurface.makeStack(usesEagerStack: false, viewportHeight: viewportHeight,
                            capture: fixture.capture, boundOwner: nil, lazyOwnerStamp: fixture.publication.stamp,
                            loadingIndicator: { EmptyView() }, rows: {
                                PassiveChatFeedSurface.makeRows(feed: feed, frameStamp: nil,
                                    lazyPrepend: (registry: fixture.runtime.registry, stamp: fixture.publication.stamp),
                                    inline: inline, confirmedChatID: { fixture.store.currentSessionID },
                                    separator: { _ in Color.clear.frame(height: 1) },
                                    row: { message, pair in
                                        fixture.row(message, pair: pair, inline: inline)
                                    })
                                Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                            })
                    }
                    .onAppear { fixture.handle.activatePresentation(owner: fixture.nativeOwner, mountID: mountID) }
                    .onDisappear { fixture.handle.deactivatePresentation(owner: fixture.nativeOwner, mountID: mountID) }
                    .onChange(of: page?.id) { _, id in
                        guard let id else { return }
                        fixture.history.transaction.acknowledgeInlineBody(pageID: id, isCurrent: fixture.current,
                            proxy: { target, anchor in
                                fixture.proxyCount += 1
                                switch target {
                                case .canonical(let rowID): proxy.scrollTo(rowID, anchor: anchor)
                                case .preview(let key):
                                    proxy.scrollTo(String(decoding: key.messageID, as: UTF8.self), anchor: anchor)
                                }
                            })
                    }
                    .onChange(of: fixture.readingJump) { _, jump in
                        if let jump { proxy.scrollTo(jump.id, anchor: jump.anchor) }
                    }
            }
        }
        .frame(width: 700, height: 440)
        .environment(fixture.services)
        .environment(\.chatExportWindowID, fixture.scope.owner.windowID)
        .environment(\.passiveTextPoolOwnerID, fixture.textLease.ownerID)
        .environment(\.passiveTextPoolReturnAuthorization, fixture.textLease.returnAuthorization)
        .environment(\.interfaceFontScale, 1)
        .environment(\.codeDisplaySettings, CodeDisplaySettings())
        .environment(\.colorScheme, .light)
    }
}

@MainActor
private final class JoinedLatestTenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Ordinary joined latest-ten native history", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"))
struct NativeOrdinaryJoinedLatestTenTests {
    @MainActor
    private struct Mount {
        let window: JoinedLatestTenWindow
        let host: NSHostingView<JoinedLatestTenContent>

        init(_ fixture: JoinedLatestTenFixture) {
            let frame = NSRect(x: -20_000, y: -20_000, width: 700, height: 440)
            let host = NSHostingView(rootView: JoinedLatestTenContent(fixture: fixture))
            self.host = host
            host.frame = NSRect(origin: .zero, size: frame.size)
            let window = JoinedLatestTenWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            self.window = window
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        func tick() async throws {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(12))
        }
    }

    @Test("Ordinary 40+6+10 paging preserves the reader and admits scoped actions and selective parts")
    func latestTenJoinedRowsAndReadingAnchors() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let fixture = try JoinedLatestTenFixture(includeParts: true)
        let mount = Mount(fixture)
        defer {
            fixture.history.leave()
            fixture.runtime.suspend()
            mount.close()
            fixture.bridge.detach()
        }
        let tail = try #require(fixture.raw.last)
        let firstVisible = try await waitForGlyph(id: tail.id, text: tail.content, fixture: fixture, mount: mount)
        let scroll = try #require(firstVisible.enclosingScrollView)
        let document = try #require(scroll.documentView)
        let lease = try #require(fixture.ledger.activeLease)
        let receipt = try #require(fixture.handle.attachmentReceipt())
        try #require(fixture.ledger.currentLazyNativeScroll(lease: lease) === scroll)
        #expect(fixture.history.rows.isEmpty && fixture.joinedRows() == nil)
        #expect(mount.window.isKeyWindow == false)
        // Metadata preparation alone cannot publish a saved earlier message.
        await fixture.history.prepare(fixture.request, isCurrent: fixture.current)
        try #require(fixture.history.state.phase == .ready && fixture.history.state.intervalRowCount == 106)
        #expect(fixture.history.state.stagedRows.isEmpty && fixture.history.rows.isEmpty)
        #expect(!textViews(in: mount.host).contains { ($0.renderPoolRowReceipt?.messageID ?? "").hasPrefix("u3-") })

        // Move only the private fixture's actual clip, then deliver one
        // explicit local paging request. No app/global wheel event is posted.
        let canonicalAnchor = try await nearTop(fixture: fixture, mount: mount, scroll: scroll,
            registry: fixture.runtime.registry, stamp: fixture.publication.stamp)
        #expect(fixture.history.rows.isEmpty && fixture.history.state.phase == .ready)
        fixture.requestOlder()
        let first = try await waitForPage(count: 40, fixture: fixture, mount: mount)
        let returned = try #require(fixture.runtime.registry.sample(rowID: canonicalAnchor.rowID,
            stamp: fixture.publication.stamp, ledger: fixture.ledger))
        expectAnchor(returned, previous: canonicalAnchor)
        #expect(first.rows.map(\.index) == Array(6..<46) && first.unreadPrefixCount == 6)
        #expect(first.rows.allSatisfy { $0.visibleTexts.isEmpty && !$0.canReadVisibleTextIndividually })
        try assertUnchanged(fixture, scroll: scroll, document: document, lease: lease, receipt: receipt)

        // A second local request can be admitted only from a realized prefix
        // marker, not from the ordinary raw registry. The real row identity
        // must survive the insertion of the oldest six.
        let prefixAnchor = try await nearTop(fixture: fixture, mount: mount, scroll: scroll,
            registry: fixture.history.transaction.previewRegistry, stamp: first.previewStamp)
        let anchorKey = try #require(first.target(nativeID: prefixAnchor.rowID))
        #expect(fixture.history.rows.count == 40 && fixture.history.state.phase == .transferred)
        fixture.requestOlder()
        let full = try await waitForPage(count: 46, fixture: fixture, mount: mount)
        let preview = try #require(fixture.history.transaction.previewRegistry.sample(rowID: prefixAnchor.rowID,
            stamp: full.previewStamp, ledger: fixture.ledger))
        expectAnchor(preview, previous: prefixAnchor)
        #expect(full.target(nativeID: prefixAnchor.rowID) == anchorKey && full.previewStamp == first.previewStamp)
        #expect(full.rows.map(\.index) == Array(0..<46) && full.logicalRowCount == 106 && full.unreadPrefixCount == 0)
        #expect(full.rows.allSatisfy { $0.visibleTexts.isEmpty && !$0.canReadVisibleTextIndividually })
        let joined = try #require(fixture.joinedRows())
        #expect(joined.feed.messages.map(\.id) == fixture.expected && joined.feed.count == 106)
        #expect(fixture.history.rows.filter { $0.role == .user }.map(\.id) == (3...12).map { "u\($0)" })
        #expect(fixture.history.rows.contains { $0.id == "u8-a1" && $0.content == "Synthetic failure" })
        #expect(fixture.history.rows.contains { $0.id == "u9-a1" && $0.wasInterrupted })
        #expect(fixture.expected.contains("u10") && !fixture.expected.contains { $0.hasPrefix("u10-a") })
        #expect(fixture.expected.filter { $0.hasPrefix("u12-a") }.count == 80)

        // Explicit fixture-local reading targets, not the application's
        // navigator/business actions. Prove clipped glyphs, not mounted labels.
        for (id, text) in [("u3-a0", "Saved answer 3 0"), ("u8-a1", "Synthetic failure"),
                           ("u9-a1", "Saved answer 9 1")] {
            fixture.readingJump = .init(id: id, anchor: .center)
            let leaf = try await waitForGlyph(id: id, text: text, fixture: fixture, mount: mount)
            let entry = try #require(full.entries.first { $0.row.messageID == id })
            #expect(leaf.enclosingScrollView === scroll)
            #expect(!(leaf.superview is PassiveOwnedMarkdownTextHost))
            #expect(fixture.history.transaction.previewRegistry.sample(rowID: entry.nativeID,
                stamp: full.previewStamp, ledger: fixture.ledger) != nil)
            #expect(fixture.runtime.registry.sample(rowID: id, stamp: fixture.publication.stamp, ledger: fixture.ledger) == nil)
        }
        #expect(fixture.proxyCount <= 2)
        try await readBeyondLatestTen(fixture, mount: mount, scroll: scroll, full: full)
        try checkSelectiveParts(fixture)

        fixture.readingJump = .init(id: tail.id, anchor: .bottom)
        let returnedTail = try await waitForGlyph(id: tail.id, text: tail.content, fixture: fixture, mount: mount)
        #expect(returnedTail.enclosingScrollView === scroll && returnedTail.superview is PassiveOwnedMarkdownTextHost)
        #expect(fixture.proxyCount <= 3 && !fixture.history.transaction.hasPendingPresentation)
        try assertUnchanged(fixture, scroll: scroll, document: document, lease: lease, receipt: receipt)
        try checkScopedActions(fixture)
        let sql = try #require(fixture.database.db)
        let savedTail = try #require(try fixture.database.getMessageTail(sessionId: fixture.scope.owner.chatID, take: 1).first)
        #expect(savedTail.id == tail.id && !savedTail.isFinished)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        print("P01 native joined ordinary: raw=60 prefix=46+10 logical=106, selective parts and explicit action seek")
    }

    private func readBeyondLatestTen(_ fixture: JoinedLatestTenFixture, mount: Mount, scroll: NSScrollView,
                                     full: PassiveInlineHistoryPresentation) async throws {
        let registry = fixture.history.transaction.previewRegistry
        let anchor = try await nearTop(fixture: fixture, mount: mount, scroll: scroll,
            registry: registry, stamp: full.previewStamp)
        let key = try #require(full.target(nativeID: anchor.rowID))
        try #require(fixture.history.rows.count == 46 && !full.hasOlder)
        fixture.requestOlder()
        let earlier = try await waitForPage(count: 56, fixture: fixture, mount: mount)
        let restored = try #require(registry.sample(rowID: anchor.rowID,
            stamp: earlier.previewStamp, ledger: fixture.ledger))
        expectAnchor(restored, previous: anchor)
        #expect(earlier.previewStamp == full.previewStamp && earlier.target(nativeID: anchor.rowID) == key)
        #expect(earlier.rows.map(\.index) == Array(-10..<46) && earlier.logicalRowCount == 106)
        let joined = try #require(fixture.joinedRows())
        let saved = try fixture.database.getMessagesBySession(sessionId: fixture.scope.owner.chatID)
        #expect(joined.feed.messages.map(\.id) == saved.map(\.id))
        #expect(joined.feed.messages.map(\.content) == saved.map(\.content))
        #expect(joined.feed.messages.suffix(106).map(\.id) == fixture.expected)
        #expect(joined.markers.count == 56 && fixture.store.messages.count == 60)
        for (id, text) in [("u1", "Saved question 1"), ("u1-a1", "Saved answer 1 1")] {
            fixture.readingJump = .init(id: id, anchor: .center)
            let leaf = try await waitForGlyph(id: id, text: text, fixture: fixture, mount: mount)
            #expect(leaf.enclosingScrollView === scroll)
        }
    }

    private func checkSelectiveParts(_ fixture: JoinedLatestTenFixture) throws {
        let joined = try #require(fixture.joinedRows())
        let older = try #require(joined.feed.messages.first { $0.id == "u1-a0" })
        let other = try #require(joined.feed.messages.first { $0.id == "u6-a0" })
        let row = fixture.row(older, pair: joined.feed.pairKeys[older.id], inline: joined)
        let action = try #require(row.partsHydration)
        let step = ToolCallInspectorStep(id: "step", name: "read_file", args: "{}", result: nil,
            callID: "shared-call", hasStoredResult: true)
        func receipt(_ message: Message) throws -> ToolResultReadReceipt {
            try #require(ToolResultReadLogic.receipt(for: step, eligible: ToolResultReadLogic.eligibleParts(in: message),
                snapshotID: message.liteToolResultSnapshotID))
        }
        let own = try receipt(older), foreign = try receipt(other)
        for message in [older, other] {
            let ids = ["reason", "text", "context", "image", "tool"].map { "\(message.id)-\($0)" }
            #expect(message.litePartRecordIDs == ids)
            #expect(MessageRenderEquality.sameParts(message.parts, [
                .reasoning(""), .text(message.content), .compiledContext(""), .image(base64: "", mimeType: "image/png"),
                .toolCall(name: "read_file", args: "{}", result: nil, callID: "shared-call")
            ]))
        }
        #expect(action.readToolResult(older.id, foreign) == nil)
        #expect(action.readToolResult(other.id, own) == nil)
        #expect(action.readToolResult(older.id, own) == "Output u1-a0")
        #expect(action.readToolResult(other.id, foreign) == "Output u6-a0")
        row.requestPartsHydration()
        let updated = try #require(fixture.joinedRows())
        let filled = try #require(updated.feed.messages.first { $0.id == older.id })
        let untouched = try #require(updated.feed.messages.first { $0.id == other.id })
        #expect(MessageRenderEquality.sameParts(untouched.parts, other.parts))
        #expect(filled.litePartRecordIDs == older.litePartRecordIDs)
        #expect(MessageRenderEquality.sameParts(filled.parts, [
            .reasoning("Reason u1-a0"), .text("Saved answer 1 0"), .compiledContext("Context u1-a0"),
            .image(base64: JoinedLatestTenFixture.png, mimeType: "image/png"),
            .toolCall(name: "read_file", args: "{\"fixture\":\"u1-a0\"}", result: nil, callID: "shared-call")
        ]))
        #expect(MessageContextSheetLogic.content(for: filled).text == "Context u1-a0")
        #expect(action.readToolResult(older.id, own) == "Output u1-a0")
    }

    private func checkScopedActions(_ fixture: JoinedLatestTenFixture) throws {
        let joined = try #require(fixture.joinedRows())
        let question = try #require(joined.feed.messages.first { $0.id == "u1" })
        let answer = try #require(joined.feed.messages.first { $0.id == "u1-a0" })
        let owner = fixture.scope.owner
        let scope = try #require(ChatMessageActionScope(windowID: owner.windowID, sessionID: owner.chatID))
        let foreign = try #require(ChatMessageActionScope(windowID: UUID(), sessionID: owner.chatID))
        #expect(MessageEditLogic.draft(from: question).text == "Saved question 1")
        #expect(MessageEditLogic.draft(from: answer).text == "Saved answer 1 0")
        let commands: [(Notification.Name, Message)] = [
            (.editMessage, question), (.resendMessage, question), (.retryMessage, answer),
            (.visibleChatRollbackRequested, question)
        ]
        // Route locally. Never post a resend, retry or rollback to the application.
        for (command, message) in commands {
            #expect(MessageEditLogic.canEdit(message) && MessageEditLogic.canResend(message))
            let note = try #require(scope.request(command, messageID: message.id))
            let id = try #require(scope.messageID(in: note, expecting: command))
            #expect(id == message.id && foreign.messageID(in: note, expecting: command) == nil)
            if command == .visibleChatRollbackRequested {
                let target = try #require(scope.visibleRollbackTarget(in: note))
                #expect(target.messageID == id && target.sessionID == owner.chatID)
            }
            let denied = fixture.history.admitAction(id, store: fixture.store,
                canModify: { _ in false }, isCurrent: { _ in fixture.current() })
            let stale = fixture.history.admitAction(id, store: fixture.store,
                canModify: { _ in true }, isCurrent: { _ in false })
            #expect(!denied && !stale && fixture.current())
        }
        // The first authorized edit may seek the selected row into the normal
        // store. The old display-only action must then lose its authority.
        let allowed = fixture.history.admitAction(question.id, store: fixture.store, canModify: { $0 == owner.chatID },
            isCurrent: { $0.nativeStamp == fixture.publication.stamp && fixture.current() })
        try #require(allowed)
        let selected = try #require(fixture.store.messages.first { $0.id == question.id })
        #expect(MessageEditLogic.draft(from: selected).text == "Saved question 1")
        #expect(fixture.store.messages.suffix(60).map(\.id) == fixture.raw.map(\.id))
        #expect(!fixture.current() && fixture.joinedRows() == nil)
    }

    @Test("One actual ordinary paging retry replaces revoked earlier content without cancelling its current request",
          arguments: [false, true])
    func expiredInlinePageRecoversOnOneRequest(invalidateState: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let fixture = try JoinedLatestTenFixture()
        let mount = Mount(fixture)
        defer {
            fixture.history.leave()
            fixture.runtime.suspend()
            mount.close()
            fixture.bridge.detach()
        }
        let tail = try #require(fixture.raw.last)
        let leaf = try await waitForGlyph(id: tail.id, text: tail.content, fixture: fixture, mount: mount)
        let scroll = try #require(leaf.enclosingScrollView)
        let document = try #require(scroll.documentView)
        let lease = try #require(fixture.ledger.activeLease)
        let attachment = try #require(fixture.handle.attachmentReceipt())
        await fixture.history.prepare(fixture.request, isCurrent: fixture.current)
        try #require(fixture.history.state.phase == .ready)
        _ = try await nearTop(fixture: fixture, mount: mount, scroll: scroll,
            registry: fixture.runtime.registry, stamp: fixture.publication.stamp)
        fixture.requestOlder()
        let oldPage = try await waitForPage(count: 40, fixture: fixture, mount: mount)
        let changedID = "u5-a0", newText = "Updated saved answer five"
        try #require(fixture.history.rows.contains { $0.id == changedID && $0.content == "Saved answer 5 0" })
        let sql = try #require(fixture.database.db)
        let chat = fixture.scope.owner.chatID
        let before = try fixture.database.getMessagesBySession(sessionId: chat)
        // One explicitly synthetic saved-row change invalidates the original
        // store epoch without touching the ordinary raw suffix or row order.
        try sql.execute("PRAGMA query_only = OFF")
        try fixture.database.insertMessage(id: changedID, sessionId: chat, role: "assistant", content: newText)
        try sql.execute("PRAGMA query_only = ON")
        let afterWrite = try fixture.database.getMessagesBySession(sessionId: chat)
        #expect(afterWrite.map(\.id) == before.map(\.id))
        #expect(afterWrite.first { $0.id == changedID }?.content == newText)
        #expect(!fixture.history.state.isPresentationCurrent(oldPage.id, request: fixture.request))
        #expect(fixture.history.transaction.publishedPage?.contentAuthorized == false)
        if invalidateState {
            // The same real expired epoch can already have been discovered
            // while attempting an exact next predecessor reservation.
            #expect(fixture.history.state.continuationPermit(pageID: oldPage.id, request: fixture.request,
                includingEarlier: true, isCurrent: fixture.current) == nil)
            try #require(fixture.history.state.phase == .unavailable)
        } else {
            try #require(fixture.history.state.phase == .transferred)
        }
        try #require(fixture.history.page(stamp: fixture.publication.stamp) == nil)
        // Read from a currently visible canonical row, not the revoked
        // preview, and deliver exactly one explicit local history request.
        let anchor = try await nearTop(fixture: fixture, mount: mount, scroll: scroll,
            registry: fixture.runtime.registry, stamp: fixture.publication.stamp, targetID: fixture.raw[0].id)
        try #require(fixture.history.rows.count == 40)
        let proxyCount = fixture.proxyCount
        fixture.requestOlder()
        let fresh = try await waitForPage(count: 40, fixture: fixture, mount: mount)
        let returned = try #require(fixture.runtime.registry.sample(rowID: anchor.rowID,
            stamp: fixture.publication.stamp, ledger: fixture.ledger))
        expectAnchor(returned, previous: anchor)
        #expect(fresh.id != oldPage.id && fresh.rows.map(\.messageID) == oldPage.rows.map(\.messageID))
        #expect(fresh.logicalRowCount == 106 && fresh.unreadPrefixCount == 6)
        #expect(!fixture.history.state.isPresentationCurrent(oldPage.id, request: fixture.request))
        #expect(fixture.history.rows.contains { $0.id == changedID && $0.content == newText })
        #expect(fixture.proxyCount <= proxyCount + 1)
        fixture.readingJump = .init(id: changedID, anchor: .center)
        let refreshed = try await waitForGlyph(id: changedID, text: newText, fixture: fixture, mount: mount)
        #expect(refreshed.enclosingScrollView === scroll)
        try assertUnchanged(fixture, scroll: scroll, document: document, lease: lease, receipt: attachment)
        let afterRetry = try fixture.database.getMessagesBySession(sessionId: chat)
        #expect(afterRetry.map(\.id) == afterWrite.map(\.id) && afterRetry.map(\.content) == afterWrite.map(\.content))
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    private func waitForPage(count: Int, fixture: JoinedLatestTenFixture, mount: Mount) async throws
        -> PassiveInlineHistoryPresentation {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            try await mount.tick()
            if fixture.history.rows.count == count, let page = fixture.history.page(stamp: fixture.publication.stamp),
               !fixture.history.transaction.hasPendingPresentation {
                try #require(fixture.history.transaction.outcome == .preserved,
                    "A published page must actually preserve the reader's native anchor")
                return page
            }
        } while ContinuousClock.now < deadline
        Issue.record("Native page did not settle. rows=\(fixture.history.rows.count) state=\(fixture.history.state.phase) outcome=\(fixture.history.transaction.outcome) denial=\(fixture.history.transaction.lastPublishRejection ?? "none")")
        throw CocoaError(.coderInvalidValue)
    }

    private func nearTop(fixture: JoinedLatestTenFixture, mount: Mount, scroll: NSScrollView,
                         registry: PassiveLazyRowRegistry, stamp: PassiveLazyPrependStamp,
                         targetID: String? = nil) async throws
        -> PassiveLazyNativeRowSample {
        let deadline = ContinuousClock.now + .seconds(6)
        var prior: PassiveLazyNativeRowSample?
        // Disable the fixture's one-time initial tail anchor via a local
        // ordinary-reader target before moving its own native clip.
        fixture.readingJump = .init(id: targetID ?? fixture.history.rows.first?.id ?? fixture.raw[0].id, anchor: .top)
        repeat {
            try await mount.tick()
            let current = fixture.handle.currentSnapshot()
            if current.offsetY > 1 / fixture.handle.scrollBackingScale {
                let doc = try #require(scroll.documentView)
                let clip = scroll.contentView
                try #require(doc.isFlipped == clip.isFlipped)
                let sign: CGFloat = doc.isFlipped ? 1 : -1
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y - sign * current.offsetY))
                scroll.reflectScrolledClipView(clip)
                prior = nil
            } else if let sample = registry.visibleAnchor(stamp: stamp, ledger: fixture.ledger),
                      !sample.isAtPhysicalBottom && !fixture.handle.isLiveScrolling {
                if prior == sample { return sample }
                prior = sample
            }
        } while ContinuousClock.now < deadline
        throw CocoaError(.coderInvalidValue)
    }

    private func expectAnchor(_ current: PassiveLazyNativeRowSample, previous: PassiveLazyNativeRowSample) {
        #expect(current.rowID == previous.rowID && current.lease == previous.lease && current.mapping == previous.mapping)
        #expect(abs(current.viewportY - previous.viewportY) < 1 / previous.scale)
        #expect(current.maxOffsetY > previous.maxOffsetY && !current.isAtPhysicalBottom)
    }

    private func assertUnchanged(_ fixture: JoinedLatestTenFixture, scroll: NSScrollView, document: NSView,
                                 lease: PassiveChatRemountLedger.Lease, receipt: PassiveChatScrollReceipt) throws {
        try #require(fixture.current() && fixture.ledger.activeLease == lease
            && fixture.ledger.currentLazyNativeScroll(lease: lease) === scroll && scroll.documentView === document
            && fixture.handle.attachmentReceipt() == receipt)
        let now = fixture.store.messages
        #expect(now.map(\.id) == fixture.raw.map(\.id) && now.map(\.content) == fixture.raw.map(\.content))
        #expect(now.map(\.isFinished) == fixture.raw.map(\.isFinished)
            && now.map(\.wasInterrupted) == fixture.raw.map(\.wasInterrupted)
            && now.map { $0.parts.map(\.id) } == fixture.raw.map { $0.parts.map(\.id) })
        #expect(fixture.publication.rawIDs == fixture.raw.map(\.id)
            && fixture.request.capture.bridge.messageCount(sessionId: fixture.scope.owner.chatID) == 116)
    }

    private func waitForGlyph(id: String, text: String, fixture: JoinedLatestTenFixture, mount: Mount) async throws
        -> PathClickTextView {
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            try await mount.tick()
            if let lease = fixture.ledger.activeLease, let reader = fixture.ledger.currentLazyNativeScroll(lease: lease),
               fixture.handle.attachmentReceipt() != nil,
               let leaf = textViews(in: mount.host).first(where: { candidate in
                   candidate.renderPoolRowReceipt?.messageID == id
                       && candidate.renderPoolReturnAuthorization?.ownerID == fixture.textLease.ownerID
                       && candidate.enclosingScrollView === reader && glyphVisible(candidate, text: text, window: mount.window)
               }) { return leaf }
        } while ContinuousClock.now < deadline
        Issue.record("Expected clipped native glyph for synthetic row \(id) not found")
        throw CocoaError(.coderInvalidValue)
    }

    private func textViews(in root: NSView) -> [PathClickTextView] {
        if let text = root as? PathClickTextView { return [text] }
        return root.subviews.flatMap { textViews(in: $0) }
    }

    private func glyphVisible(_ view: PathClickTextView, text: String, window: NSWindow) -> Bool {
        guard view.window === window, !view.isHiddenOrHasHiddenAncestor,
              let storage = view.textStorage, storage.string.contains(text), !text.isEmpty,
              let container = view.textContainer, let layout = view.layoutManager,
              let clip = view.enclosingScrollView?.contentView else { return false }
        let range = (storage.string as NSString).range(of: text)
        guard range.location != NSNotFound else { return false }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return false }
        let origin = view.textContainerOrigin
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
        let clipped = view.convert(rect, to: clip).intersection(clip.bounds)
        let local = rect.intersection(view.visibleRect)
        return !local.isNull && local.width > 0 && local.height > 0
            && !clipped.isNull && clipped.width > 0 && clipped.height > 0
    }
}
