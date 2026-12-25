import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// Opt-in local *component* probes: real private SQLite reads, passive turn
/// projection and one real selectable text leaf, not app history/navigation.
/// No user input, profile preferences, network, or active chat is involved.
@MainActor
@Suite("Local history tail to native text leaf", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_LOCAL_TEXT_LEAF"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeLocalHistoryTextLeafVisibilityTests {
    private static let appearance = PassiveRenderAppearance(theme: .paper, language: .english)
    private static let width: CGFloat = 560

    @MainActor @Observable
    fileprivate final class Fixture {
        let projectRoot: String
        var text: String? = nil

        init(projectRoot: String) {
            self.projectRoot = projectRoot
        }
    }

    @Test("Measure actual local tail read and first observed native text layout")
    func observeLatestTextAfterTailRead() async throws {
        try #require(TestRunDetector.isRunningTests)
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty, "Native offscreen layout needs WindowServer")

        // Counterbalance the sample order; each sample uses distinct but
        // equal-length text and its own in-memory database.
        for round in 1...3 {
            let sizes = round.isMultiple(of: 2) ? [4_000, 11] : [11, 4_000]
            for rows in sizes {
                try await measure(rows: rows, round: round)
            }
        }
    }


    private typealias DisplayPolicy = ChatTurnDisplayPolicy

    /// Fixture metadata is the explicit completion oracle; neither a user row
    /// nor persisted isFinished alone establishes completion of its whole turn.
    private struct TurnFixtureRow {
        let id: String
        let role: String
        let body: String
        let marker: String
        let kind: DisplayPolicy.RowKind
        let finished: Bool
        let protection: Set<DisplayPolicy.Protection>
    }

    @Test("Read anchored private SQLite spans, apply user-request projection and reveal real native text")
    func observeProjectedTurnAndReread() async throws {
        try #require(TestRunDetector.isRunningTests)
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty, "Native offscreen layout needs WindowServer")

        let session = UUID().uuidString
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-turn-leaf-\(session)", isDirectory: true)
        try #require(!FileManager.default.fileExists(atPath: root.path))
        let database = DatabaseManager.createInMemory()
        let isPrivate = database.isInMemory && database.dbPath == ":memory:"
        try #require(isPrivate)
        _ = try #require(database.startupReadReceipt)
        let groups = makeTurnFixture(session: session)
        let allRows = groups.flatMap { $0 }
        try seedTurnFixture(groups, session: session, root: root, database: database)
        let owner = DisplayPolicy.Owner(windowID: UUID(), chatID: session, displayGeneration: UUID())

        // Test-only composition over an immutable private fixture. The separate
        // anchor/position/body reads do not establish concurrent atomicity.
        let initialValue = try database.readLocalDisplayTurnBoundaries(
            sessionID: session, count: DisplayPolicy.userRequestLimit - 1
        )
        let initial = try #require(initialValue)
        let initialRows = Array(groups.suffix(9)).flatMap { $0 }
        let initialAnchors = groups.suffix(9).compactMap { $0.first?.id }
        #expect(initial.userAnchors.map(\.id) == initialAnchors)
        #expect(initial.precedingUser?.id == groups[5][0].id)
        #expect(initial.upper?.id == allRows.last?.id)
        #expect(!initial.upperIsExclusive)
        #expect(initial.userAnchors.allSatisfy { $0.createdAt == 42 })
        let first = try readFixtureSpan(initial, session: session, database: database)
        let firstPolicyRows = try verifiedPolicyRows(first, expected: initialRows)
        let needsEarlier = DisplayPolicy.project(
            rows: firstPolicyRows, owner: owner, contiguousRowsConfirmed: true,
            earlierRowsPossible: true, newerRowsPossible: false
        )
        #expect(needsEarlier.boundaryStatus == .earlierRowsNeeded)
        #expect(needsEarlier.knownUserRequestCount == 9)
        #expect(needsEarlier.olderUnprotectedRequestIDs.isEmpty)
        let firstRetained = try selectedRecords(needsEarlier, records: first)
        #expect(firstRetained.map(\.id) == first.map(\.id))

        let previousValue = try database.readLocalDisplayTurnBoundaries(
            sessionID: session, beforeUserID: groups[6][0].id, count: 4
        )
        let previous = try #require(previousValue)
        #expect(previous.userAnchors.map(\.id) == (2...5).map { groups[$0][0].id })
        #expect(previous.precedingUser?.id == groups[1][0].id)
        #expect(previous.upper == initial.userAnchors.first && previous.upperIsExclusive)
        let older = try readFixtureSpan(previous, session: session, database: database)
        let combined = older + first
        let combinedExpected = groups.dropFirst(2).flatMap { $0 }
        let combinedPolicyRows = try verifiedPolicyRows(combined, expected: combinedExpected)
        let projection = DisplayPolicy.project(
            rows: combinedPolicyRows, owner: owner, contiguousRowsConfirmed: true,
            earlierRowsPossible: true, newerRowsPossible: false
        )
        #expect(projection.boundaryStatus == .ready)
        #expect(projection.knownUserRequestCount == 13)
        #expect(projection.olderUnprotectedRequestIDs == Set((2...4).map { groups[$0][0].id }))
        let rendered = try selectedRecords(projection, records: combined)
        let expectedProjection = groups.dropFirst(5).flatMap { $0 }
        _ = try verifiedPolicyRows(rendered, expected: expectedProjection)
        #expect(projection.turns.first(where: { $0.userAnchorID == groups[13][0].id })?.range.count == 66)
        let latest = try #require(rendered.last)
        let expectedLatest = try #require(expectedProjection.last)

        let fixture = Fixture(projectRoot: root.path)
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        try await Task.sleep(for: .milliseconds(15))
        mount.host.layoutSubtreeIfNeeded()
        mount.window.displayIfNeeded()
        try #require(mount.host.window === mount.window && positiveArea(mount.host.bounds))
        try #require(textViews(in: mount.host).isEmpty)
        try await revealFixtureRecord(latest, expected: expectedLatest, fixture: fixture, mount: mount)

        // Explicit test-only reread, not application navigation or a scroll
        // action. Recover an older response via a fresh exclusive SQL receipt.
        let rereadValue = try database.readLocalDisplayTurnBoundaries(
            sessionID: session, beforeUserID: groups[3][0].id, count: 1
        )
        let rereadReceipt = try #require(rereadValue)
        #expect(rereadReceipt.userAnchors.map(\.id) == [groups[2][0].id])
        #expect(rereadReceipt.upper?.id == groups[3][0].id && rereadReceipt.upperIsExclusive)
        let reread = try readFixtureSpan(rereadReceipt, session: session, database: database)
        _ = try verifiedPolicyRows(reread, expected: groups[2])
        let oldResponse = try #require(reread.last)
        let expectedOld = try #require(groups[2].last)
        try await revealFixtureRecord(oldResponse, expected: expectedOld, fixture: fixture, mount: mount)
        #expect(!hasVisibleMarker(expectedText: expectedLatest.body, marker: expectedLatest.marker, mount: mount))

        // Supply protection from the actual observed synthetic response, and
        // verify that protection keeps its entire older turn, not one row.
        let visibleRows = try verifiedPolicyRows(combined, expected: combinedExpected, visibleID: oldResponse.id)
        let withVisible = DisplayPolicy.project(
            rows: visibleRows, owner: owner, contiguousRowsConfirmed: true,
            earlierRowsPossible: true, newerRowsPossible: false
        )
        #expect(withVisible.boundaryStatus == .ready)
        #expect(withVisible.knownUserRequestCount == 13)
        #expect(withVisible.olderUnprotectedRequestIDs == Set((3...4).map { groups[$0][0].id }))
        let protected = try selectedRecords(withVisible, records: combined)
        let expectedProtected = groups[2] + expectedProjection
        _ = try verifiedPolicyRows(protected, expected: expectedProtected)

        let unchanged = try database.getMessagesBySession(sessionId: session)
        _ = try verifiedPolicyRows(unchanged, expected: allRows)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    private func makeTurnFixture(session: String) -> [[TurnFixtureRow]] {
        var ordinal = 0
        func makeRow(id: String, role: String, kind: DisplayPolicy.RowKind,
                     finished: Bool, protection: Set<DisplayPolicy.Protection> = []) -> TurnFixtureRow {
            defer { ordinal += 1 }
            return TurnFixtureRow(id: id, role: role, body: rowText(session: session, index: ordinal),
                                  marker: rowMarker(index: ordinal), kind: kind,
                                  finished: finished, protection: protection)
        }
        func group(anchor: String, replies: Int, completion: DisplayPolicy.Completion) -> [TurnFixtureRow] {
            // Deliberately keep user storage flags true even for the unknown
            // and incomplete groups, to exercise independence from outcome metadata.
            var result = [makeRow(id: anchor, role: "user", kind: .user(completion), finished: true)]
            for i in 0..<replies {
                let active = completion == .incomplete
                result.append(makeRow(id: "\(anchor)-a-\(i)", role: "assistant", kind: .response,
                                      finished: !active, protection: active ? [.active] : []))
            }
            return result
        }

        var groups: [[TurnFixtureRow]] = []
        for n in 1...13 {
            if n == 13 {
                groups.append(group(anchor: "unknown", replies: 1, completion: .unknown))
            }
            // Reverse lexical anchors and variable-sized actual reply sets.
            groups.append(group(anchor: "u\(100 - n)", replies: n == 13 ? 65 : (n % 3) + 1,
                                completion: .complete))
        }
        groups.append(group(anchor: "unfinished", replies: 1, completion: .incomplete))
        return groups
    }

    private func seedTurnFixture(_ groups: [[TurnFixtureRow]], session: String, root: URL,
                                 database: DatabaseManager) throws {
        let foreign = "\(session)-foreign"
        try database.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try database.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        try database.insertSession(id: foreign, projectId: "fixture", title: "Foreign fixture", directory: root.path)
        try database.inTransaction {
            for (index, group) in groups.enumerated() {
                try database.insertMessage(id: "foreign-\(index)", sessionId: foreign,
                                           role: "user", content: "Foreign synthetic row")
                for row in group {
                    try database.insertMessage(id: row.id, sessionId: session, role: row.role,
                                               content: row.body, isFinished: row.finished)
                }
            }
        }
        // Same-second ordering is forced only in this private in-memory database.
        let sql = try #require(database.db)
        try sql.execute("UPDATE messages SET created_at = 42")
    }

    /// Test-only span materialization using existing positional read APIs.
    /// The fixture is immutable between the metadata and payload reads.
    private func readFixtureSpan(_ receipt: LocalDisplayTurnBoundaries, session: String,
                                 database: DatabaseManager) throws -> [MessageRecord] {
        let first = try #require(receipt.userAnchors.first)
        let upper = try #require(receipt.upper)
        let startValue = try database.messagePosition(sessionId: session, messageID: first.id)
        let upperValue = try database.messagePosition(sessionId: session, messageID: upper.id)
        let start = try #require(startValue)
        let end = try #require(upperValue)
        let length = end - start + (receipt.upperIsExclusive ? 0 : 1)
        try #require(length > 0)
        let records = try database.getMessagesBySession(sessionId: session, limit: length, offset: start)
        try #require(records.count == length && records.first?.id == first.id)
        if receipt.upperIsExclusive {
            try #require(records.last?.id != upper.id)
        } else {
            try #require(records.last?.id == upper.id)
        }
        let allOwned = records.allSatisfy { $0.sessionId == session }
        try #require(allOwned)
        return records
    }

    /// Verify complete independent fixture contents before using completion
    /// metadata. The input IDs come from SQLite, not from the expected array.
    private func verifiedPolicyRows(_ records: [MessageRecord], expected: [TurnFixtureRow],
                                    visibleID: String? = nil) throws -> [DisplayPolicy.Row] {
        let ids = records.map(\.id)
        let expectedIDs = expected.map(\.id)
        try #require(ids == expectedIDs)
        try #require(Set(ids).count == ids.count)
        let bodies = records.map(\.content)
        let expectedBodies = expected.map(\.body)
        try #require(bodies == expectedBodies)
        let roles = records.map(\.role)
        let expectedRoles = expected.map(\.role)
        try #require(roles == expectedRoles)
        let finished = records.map(\.isFinished)
        let expectedFinished = expected.map(\.finished)
        try #require(finished == expectedFinished)
        return zip(records, expected).map { pair in
            let (record, known) = pair
            var protection = known.protection
            if record.id == visibleID { protection.insert(.visible) }
            return DisplayPolicy.Row(id: record.id, kind: known.kind, protection: protection)
        }
    }

    private func selectedRecords(_ projection: DisplayPolicy.Projection,
                                 records: [MessageRecord]) throws -> [MessageRecord] {
        var result: [MessageRecord] = []
        var previousUpper = 0
        for range in projection.initialRetainedRanges {
            try #require(!range.isEmpty && range.lowerBound >= previousUpper && range.upperBound <= records.count)
            result.append(contentsOf: records[range])
            previousUpper = range.upperBound
        }
        return result
    }

    private func revealFixtureRecord(_ record: MessageRecord, expected: TurnFixtureRow,
                                     fixture: Fixture, mount: Mount) async throws {
        try #require(record.id == expected.id && record.content == expected.body)
        fixture.text = record.content
        let deadline = ContinuousClock.now + .seconds(4)
        var observed = false
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            let visible = hasVisibleMarker(expectedText: expected.body, marker: expected.marker, mount: mount)
            if visible {
                observed = true
                break
            }
            try await Task.sleep(for: .milliseconds(4))
        } while ContinuousClock.now < deadline
        try #require(observed, "Expected SQLite record \(expected.id) never entered the real TextKit clip")
    }

    private func measure(rows: Int, round: Int) async throws {
        let session = UUID().uuidString
        // No directory is created. Plain fictional words may only be checked
        // as possible relative paths under this explicit absent fixture root,
        // never the caller's working directory or home.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-history-leaf-\(session)", isDirectory: true)
        try #require(!FileManager.default.fileExists(atPath: root.path))
        let database = DatabaseManager.createInMemory()
        let isPrivate = database.isInMemory && database.dbPath == ":memory:"
        try #require(isPrivate)
        _ = try #require(database.startupReadReceipt)
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: root)
        try seed(rows: rows, session: session, root: root, database: database)

        let fixture = Fixture(projectRoot: root.path)
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        // Settle the empty native host before starting the component timer.
        try await Task.sleep(for: .milliseconds(15))
        mount.host.layoutSubtreeIfNeeded()
        mount.window.displayIfNeeded()
        let mounted = mount.host.window === mount.window && positiveArea(mount.host.bounds)
        try #require(mounted)
        let empty = textViews(in: mount.host).isEmpty
        try #require(empty, "There must be no pre-rendered text leaf")

        let expectedID = "\(session)-\(rows - 1)"
        let expectedText = rowText(session: session, index: rows - 1)
        let marker = rowMarker(index: rows - 1)
        let start = ContinuousClock.now
        let tail = bridge.loadMessageTail(sessionId: session, take: ChatWindowLogic.initialTail)
        let readEnd = ContinuousClock.now
        let latest = try #require(tail.last)
        let isLatest = latest.id == expectedID && latest.content == expectedText
        try #require(isLatest)
        #expect(tail.count == min(rows, ChatWindowLogic.initialTail))
        let reveal = ContinuousClock.now
        fixture.text = latest.content

        let deadline = reveal + .seconds(4)
        var observed: ContinuousClock.Instant?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if hasVisibleMarker(expectedText: expectedText, marker: marker, mount: mount) {
                observed = ContinuousClock.now
                break
            }
            try await Task.sleep(for: .milliseconds(4))
        } while ContinuousClock.now < deadline
        let first = try #require(observed, "The expected latest text and a positive glyph rectangle must enter the fixed clip")
        // Neither a geometry-only placeholder nor an old row may satisfy the
        // observation. The entire actual text storage is checked by the probe.
        #expect(!FileManager.default.fileExists(atPath: root.path))
        print("P01 text_leaf round=\(round) rows=\(rows) tail_count=\(tail.count) " +
              "read_ms=\(milliseconds(start.duration(to: readEnd))) " +
              "layout_observed_ms=\(milliseconds(reveal.duration(to: first))) " +
              "total_observed_ms=\(milliseconds(start.duration(to: first)))")
    }

    private func rowMarker(index: Int) -> String {
        let digits = String(index)
        let ordinal = String(repeating: "0", count: max(0, 6 - digits.count)) + digits
        return "Record \(ordinal)"
    }

    private func rowText(session: String, index: Int) -> String {
        "\(rowMarker(index: index)) fixture \(session) ordinary synthetic history question."
    }

    private func seed(rows: Int, session: String, root: URL, database: DatabaseManager) throws {
        try database.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try database.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        try database.inTransaction {
            for index in 0..<rows {
                try database.insertMessage(id: "\(session)-\(index)", sessionId: session,
                                           role: "user", content: rowText(session: session, index: index),
                                           isFinished: true)
            }
        }
    }

    private func textViews(in root: NSView) -> [PathClickTextView] {
        if let text = root as? PathClickTextView { return [text] }
        return root.subviews.flatMap { textViews(in: $0) }
    }

    private func hasVisibleMarker(expectedText: String, marker: String, mount: Mount) -> Bool {
        let views = textViews(in: mount.host)
        guard views.count == 1, let view = views.first,
              view.window === mount.window, !view.isHiddenOrHasHiddenAncestor,
              let storage = view.textStorage, storage.string == expectedText,
              let container = view.textContainer, let layout = view.layoutManager else { return false }

        let characterRange = (storage.string as NSString).range(of: marker)
        guard characterRange.location != NSNotFound, characterRange.length > 0 else { return false }
        // Study real TextKit layout attached to the actual production view.
        // This is observed layout intersection, not compositor paint.
        let glyphRange = layout.glyphRange(forCharacterRange: characterRange, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return false }
        let inContainer = layout.boundingRect(forGlyphRange: glyphRange, in: container)
        let origin = view.textContainerOrigin
        let inView = inContainer.offsetBy(dx: origin.x, dy: origin.y)
        guard positiveArea(inView), positiveArea(view.visibleRect) else { return false }
        let visible = inView.intersection(view.visibleRect)
        guard positiveArea(visible) else { return false }
        let inHost = view.convert(visible, to: mount.host)
        return positiveArea(inHost.intersection(mount.host.bounds))
    }

    private func positiveArea(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.minX.isFinite && rect.maxX.isFinite
            && rect.minY.isFinite && rect.maxY.isFinite
            && rect.maxX > rect.minX && rect.maxY > rect.minY
    }

    private func milliseconds(_ value: Duration) -> Double {
        let parts = value.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1_000_000_000_000_000
    }

    private struct Content: View {
        @Bindable var fixture: Fixture

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                if let text = fixture.text {
                    SelectableMarkdownTextView(
                        text: text, fontSize: 14, projectRoot: fixture.projectRoot,
                        appearance: NativeLocalHistoryTextLeafVisibilityTests.appearance
                    )
                    .frame(width: NativeLocalHistoryTextLeafVisibilityTests.width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(NativeLocalHistoryTextLeafVisibilityTests.appearance.color(\.surface))
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V) {
            let frame = NSRect(x: 0, y: 0, width: 640, height: 360)
            host = NSHostingView(rootView: root)
            host.frame = frame
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
