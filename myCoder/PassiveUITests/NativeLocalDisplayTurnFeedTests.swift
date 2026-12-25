import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// Opt-in test-only composition of a private SQLite transcript, its existing
/// passive policy, shared production feed stack and real selectable text
/// leaves. No AppState, MessageStore, active chat or system input. Explicit
/// fixture scroll requests are not evidence of production anchor restoration.
@MainActor
@Suite("Local turn feed native visibility", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeLocalDisplayTurnFeedTests {
    private typealias Policy = ChatTurnDisplayPolicy

    private struct SeedRow {
        let id: String
        let role: String
        let text: String
        let kind: Policy.RowKind
        let protection: Set<Policy.Protection>
        let finished: Bool
    }

    fileprivate struct DisplayRow: Identifiable {
        let id: String
        let text: String
    }

    @MainActor @Observable
    fileprivate final class Fixture {
        struct Request: Equatable {
            let id: String
            let nonce = UUID()
        }
        let root: String
        var rows: [DisplayRow]
        var request: Request?

        init(root: String, rows: [MessageRecord]) {
            self.root = root
            self.rows = rows.map { DisplayRow(id: $0.id, text: $0.content) }
        }
    }

    private struct Geometry {
        let visibleIDs: [String]
        let anchorTop: CGFloat
    }

    @Test("Ten latest user requests and protected older group enter real feed; SQL page restores with fixture anchor")
    func anchoredNativeFeed() async throws {
        try #require(TestRunDetector.isRunningTests)
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty, "Native offscreen layout needs WindowServer")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-turn-feed-\(UUID().uuidString)", isDirectory: true)
        try #require(!FileManager.default.fileExists(atPath: root.path))
        let session = UUID().uuidString
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        _ = try #require(db.startupReadReceipt)
        let groups = makeGroups(session: session)
        try seed(groups, chat: session, root: root, db: db)

        // The data set is immutable throughout the test. Metadata and body
        // queries are separate, so this fixture does not claim atomicity
        // under live appends. Outcome metadata is explicit and not a selection gate.
        let receiptValue = try db.readLocalDisplayTurnBoundaries(sessionID: session, count: 14)
        let receipt = try #require(receiptValue)
        let expected = groups.dropFirst().flatMap { $0 }
        #expect(receipt.userAnchors.map(\.id) == groups.dropFirst().map { $0[0].id })
        #expect(receipt.precedingUser?.id == groups[0][0].id)
        #expect(receipt.upper?.id == groups.last?.last?.id && !receipt.upperIsExclusive)
        let records = try readSpan(receipt, chat: session, db: db)
        let policyRows = try verifiedRows(records, expected: expected)
        let owner = Policy.Owner(windowID: UUID(), chatID: session, displayGeneration: UUID())
        let projection = Policy.project(rows: policyRows, owner: owner,
                                        contiguousRowsConfirmed: true, earlierRowsPossible: true,
                                        newerRowsPossible: false)
        #expect(projection.boundaryStatus == .ready && projection.knownUserRequestCount == 14)
        #expect(projection.olderUnprotectedRequestIDs == Set((2...4).map { groups[$0][0].id }))
        #expect(projection.turns.first(where: { $0.userAnchorID == groups[12][0].id })?.range.count == 66)
        let initial = projection.initialRetainedRanges.flatMap { records[$0] }
        let expectedInitial = groups[1] + groups.dropFirst(5).flatMap { $0 }
        _ = try verifiedRows(initial, expected: expectedInitial)
        #expect(initial.count > 60)

        let fixture = Fixture(root: root.path, rows: initial)
        let window = Mount(Content(fixture: fixture))
        defer { window.close() }
        let latestID = try #require(initial.last?.id)
        _ = try await settle(fixture, window: window, anchor: latestID)
        #expect((2...4).allSatisfy { n in !fixture.rows.contains { $0.id == groups[n][0].id } })

        // Navigate only this fixture. Demonstrate the extra older protected
        // turn's real text and then capture the first recent user anchor.
        fixture.request = .init(id: groups[1][0].id)
        _ = try await settle(fixture, window: window, anchor: groups[1][0].id)
        let anchorID = groups[5][0].id
        fixture.request = .init(id: anchorID)
        let before = try await settle(fixture, window: window, anchor: anchorID)

        // Independently reread the omitted older groups, with the first
        // recent user anchor as a validated exclusive receipt.
        let oldValue = try db.readLocalDisplayTurnBoundaries(
            sessionID: session, beforeUserID: anchorID, count: 3
        )
        let oldReceipt = try #require(oldValue)
        #expect(oldReceipt.userAnchors.map(\.id) == (2...4).map { groups[$0][0].id })
        #expect(oldReceipt.precedingUser?.id == groups[1][0].id)
        #expect(oldReceipt.upper?.id == anchorID && oldReceipt.upperIsExclusive)
        let older = try readSpan(oldReceipt, chat: session, db: db)
        _ = try verifiedRows(older, expected: groups[2...4].flatMap { $0 })
        let at = try #require(initial.firstIndex { $0.id == anchorID })
        let restored = Array(initial.prefix(at)) + older + Array(initial.dropFirst(at))
        _ = try verifiedRows(restored, expected: expected)
        fixture.rows = restored.map { DisplayRow(id: $0.id, text: $0.content) }

        // Explicit fixture reattachment after the list changes. This is an
        // observable component result, not a production history adapter.
        try await Task.sleep(for: .milliseconds(20))
        window.host.layoutSubtreeIfNeeded()
        fixture.request = .init(id: anchorID)
        let after = try await settle(fixture, window: window, anchor: anchorID)
        #expect(abs(before.anchorTop - after.anchorTop) <= 1)
        let oldReply = try #require(older.last?.id)
        fixture.request = .init(id: oldReply)
        let olderVisible = try await settle(fixture, window: window, anchor: oldReply)
        #expect(olderVisible.visibleIDs.contains(oldReply))
        fixture.request = .init(id: latestID)
        _ = try await settle(fixture, window: window, anchor: latestID)

        _ = try verifiedRows(db.getMessagesBySession(sessionId: session), expected: groups.flatMap { $0 })
        #expect(!FileManager.default.fileExists(atPath: root.path))
        print("P01_TURN_FEED initial_rows=\(initial.count) restored_rows=\(restored.count) " +
              "known_requests=\(projection.knownUserRequestCount) older_page=\(older.count) " +
              "anchor_delta=\(abs(before.anchorTop - after.anchorTop)) old_visible=1")
    }

    private func makeGroups(session: String) -> [[SeedRow]] {
        var groups: [[SeedRow]] = []
        for n in 0..<15 {
            // 13 complete, one unknown, one unfinished active. A pin on an
            // older user retains its whole group outside the latest ten.
            let completion: Policy.Completion = n == 13 ? .unknown : n == 14 ? .incomplete : .complete
            let user = "fixture-user-\(100 - n)" // reverse lexical order
            var group = [SeedRow(id: user, role: "user", text: "Fictional \(session) user \(n)",
                                 kind: .user(completion), protection: n == 1 ? [.pinned] : [], finished: true)]
            for i in 0..<(n == 12 ? 65 : n % 3 + 1) {
                group.append(SeedRow(id: "\(user)-response-\(i)", role: "assistant",
                                     text: "Fictional \(session) response \(n) number \(i)",
                                     kind: .response, protection: n == 14 ? [.active] : [],
                                     finished: n != 14))
            }
            groups.append(group)
        }
        return groups
    }

    private func seed(_ groups: [[SeedRow]], chat: String, root: URL, db: DatabaseManager) throws {
        let foreign = "\(chat)-foreign"
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: chat, projectId: "fixture", title: "Fixture", directory: root.path)
        try db.insertSession(id: foreign, projectId: "fixture", title: "Foreign", directory: root.path)
        try db.inTransaction {
            for (index, group) in groups.enumerated() {
                try db.insertMessage(id: "foreign-\(index)", sessionId: foreign, role: "user",
                                     content: "Foreign fictional row")
                for row in group {
                    try db.insertMessage(id: row.id, sessionId: chat, role: row.role,
                                         content: row.text, isFinished: row.finished)
                }
            }
        }
        let sql = try #require(db.db)
        try sql.execute("UPDATE messages SET created_at = 42")
    }

    private func readSpan(_ receipt: LocalDisplayTurnBoundaries, chat: String,
                          db: DatabaseManager) throws -> [MessageRecord] {
        let first = try #require(receipt.userAnchors.first)
        let upper = try #require(receipt.upper)
        let startValue = try db.messagePosition(sessionId: chat, messageID: first.id)
        let endValue = try db.messagePosition(sessionId: chat, messageID: upper.id)
        let start = try #require(startValue)
        let end = try #require(endValue)
        let length = end - start + (receipt.upperIsExclusive ? 0 : 1)
        try #require(length > 0)
        let records = try db.getMessagesBySession(sessionId: chat, limit: length, offset: start)
        try #require(records.count == length && records.first?.id == first.id)
        try #require(records.allSatisfy { $0.sessionId == chat })
        if receipt.upperIsExclusive {
            try #require(records.last?.id != upper.id)
        } else {
            try #require(records.last?.id == upper.id)
        }
        return records
    }

    private func verifiedRows(_ records: [MessageRecord], expected: [SeedRow]) throws -> [Policy.Row] {
        let ids = records.map(\.id)
        try #require(ids == expected.map(\.id))
        try #require(Set(ids).count == ids.count)
        try #require(records.map(\.content) == expected.map(\.text))
        try #require(records.map(\.role) == expected.map(\.role))
        try #require(records.map(\.isFinished) == expected.map(\.finished))
        return zip(records, expected).map { pair in
            Policy.Row(id: pair.0.id, kind: pair.1.kind, protection: pair.1.protection)
        }
    }

    private func settle(_ fixture: Fixture, window: Mount, anchor: String) async throws -> Geometry {
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: Geometry?
        repeat {
            window.host.layoutSubtreeIfNeeded()
            window.window.displayIfNeeded()
            if let observed = geometry(fixture.rows, window: window, anchor: anchor) {
                if let previous, previous.visibleIDs == observed.visibleIDs,
                   abs(previous.anchorTop - observed.anchorTop) <= 0.25 {
                    return observed
                }
                previous = observed
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw GeometryFailure.unsettled
    }

    private enum GeometryFailure: Error { case unsettled }

    private func geometry(_ rows: [DisplayRow], window: Mount, anchor: String) -> Geometry? {
        var lookup: [String: String] = [:]
        for row in rows {
            guard lookup.updateValue(row.id, forKey: row.text) == nil else { return nil }
        }
        let views = leaves(in: window.host)
        var seen = Set<String>()
        var positions: [(id: String, top: CGFloat)] = []
        var observedScroll: NSScrollView?
        for view in views {
            guard view.window === window.window, !view.isHiddenOrHasHiddenAncestor,
                  let storage = view.textStorage, storage.length > 0,
                  let container = view.textContainer, let layout = view.layoutManager,
                  let scroll = view.enclosingScrollView, scroll.window === window.window else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: 0, length: storage.length),
                                            actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            let origin = view.textContainerOrigin
            let glyph = layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: origin.x, dy: origin.y)
            let clip = scroll.contentView
            let inClip = view.convert(glyph, to: clip)
            guard positiveArea(glyph.intersection(view.visibleRect)),
                  positiveArea(inClip.intersection(clip.bounds)) else { continue }
            guard let id = lookup[storage.string], seen.insert(id).inserted else { return nil }
            if let observedScroll, observedScroll !== scroll { return nil }
            observedScroll = scroll
            let top = clip.isFlipped ? inClip.minY - clip.bounds.minY : clip.bounds.maxY - inClip.maxY
            positions.append((id: id, top: top))
        }
        let actual = positions.sorted { $0.top < $1.top }.map(\.id)
        guard actual == rows.map(\.id).filter({ seen.contains($0) }),
              let anchorTop = positions.first(where: { $0.id == anchor })?.top else { return nil }
        return Geometry(visibleIDs: actual, anchorTop: anchorTop)
    }

    private func leaves(in root: NSView) -> [PathClickTextView] {
        if let text = root as? PathClickTextView { return [text] }
        return root.subviews.flatMap { leaves(in: $0) }
    }

    private func positiveArea(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.width > 0 && rect.height > 0
            && rect.minX.isFinite && rect.maxX.isFinite && rect.minY.isFinite && rect.maxY.isFinite
    }

    private struct Content: View {
        @Bindable var fixture: Fixture

        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    ChatFeedStackLayout.make(
                        usesEagerStack: false, viewportHeight: 360,
                        loadingIndicator: { EmptyView() },
                        rows: {
                            ForEach(fixture.rows) { row in
                                SelectableMarkdownTextView(
                                    text: row.text, fontSize: 14, projectRoot: fixture.root,
                                    appearance: PassiveRenderAppearance(theme: .paper, language: .english)
                                )
                                .frame(width: 500, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .id(row.id)
                            }
                        }
                    )
                }
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .onChange(of: fixture.request) { _, request in
                    if let request { proxy.scrollTo(request.id, anchor: .top) }
                }
            }
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V) {
            let frame = NSRect(x: -20_000, y: -20_000, width: 640, height: 360)
            host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
