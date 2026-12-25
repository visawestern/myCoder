import Foundation
import Testing
import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Uses a fictional in-memory SQLite transcript and the actual canonical
/// display projection. A folded raw thinking row has no display ID, so
/// display-only protection would be insufficient to retain its user group.
@Suite("Exact structural receipt adapter with folded raw protection")
struct PassiveStructuralReceiptAdapterTests {
    private typealias Window = PassiveChatPresentationWindow
    private typealias Span = PassiveStructuralSpanReceipt
    private let owner = ChatTurnDisplayPolicy.Owner(
        windowID: UUID(), chatID: "synthetic-folded-adapter", displayGeneration: UUID())
    private let root = "/synthetic/folded-adapter"

    @Test("A folded protected old raw row retains its whole user group through the typed adapter")
    func foldedRawProtectionSurvivesAdapter() throws {
        let database = DatabaseManager.createInMemory()
        try #require(database.isInMemory && database.dbPath == ":memory:")
        try database.insertProject(id: "synthetic", name: "Synthetic", path: root)
        try database.insertSession(id: owner.chatID, projectId: "synthetic", title: "Fixture", directory: "")
        var raw: [Message] = []
        for index in 0..<12 {
            let group = [
                Message(id: "u\(index)", role: .user, content: "Question \(index)", isFinished: true),
                Message(id: "t\(index)", role: .assistant, content: "",
                        reasoning: "Thinking \(index)", isFinished: true),
                Message(id: "a\(index)-error", role: .assistant, content: "Error \(index)",
                        isFinished: index != 2)
            ]
            for row in group {
                try database.insertMessage(id: row.id, sessionId: owner.chatID,
                                           role: row.role == .user ? "user" : "assistant",
                                           content: row.content,
                                           reasoning: row.reasoning.isEmpty ? nil : row.reasoning,
                                           isFinished: row.isFinished)
            }
            raw.append(contentsOf: group)
        }

        let before = try database.getMessagesBySession(sessionId: owner.chatID)
        let span = try #require(try database.readLocalDisplayHistorySpan(
            sessionID: owner.chatID, userAnchorCount: 12))
        #expect(span.rows.map(\.position.id) == raw.map(\.id))
        let displayed = ChatFeedRenderLogic.snapshot(from: raw)
        let displayedIDs = displayed.messages.map(\.id)
        #expect(!displayedIDs.contains("t1"))
        #expect(displayed.messages.first(where: { $0.id == "a1-error" })?.reasoning.contains("Thinking 1") == true)

        let revision = UUID()
        let receipt = try self.receipt(span, raw: raw, displayed: displayed, revision: revision, protected: ["t1"])
        #expect(receipt.latestUserAnchors.map(\.id) == (2..<12).map { "u\($0)" })
        #expect(receipt.hiddenRawIDs == ["u0", "t0", "a0-error"])
        #expect(receipt.hiddenDisplayedIDs == ["u0", "a0-error"])
        // Deliberately no display protection: t1 has been folded out of the display.
        let evidence = try #require(Window.Evidence.validated(
            receipt: receipt, canonical: displayed, owner: owner, projectRoot: root,
            sourceRevision: revision, protectedDisplayIDs: [], confirmedBottom: true,
            searchingOrSeeking: false))
        let window = Window(canonical: displayed, evidence: evidence)
        #expect(window.hiddenPrefixCount == receipt.hiddenDisplayedIDs.count)
        #expect(window.presentedIDs == Array(displayedIDs.dropFirst(2)))
        #expect(window.presentedIDs.first == "u1")
        #expect(window.presentedIDs.contains("a1-error"))
        #expect(window.presentedIDs.contains("a2-error"))
        #expect(window.presentedIDs.filter { $0.hasPrefix("u") }.count == 11)
        #expect(window.presentation(canonical: displayed, owner: owner).messages.map(\.id) == window.presentedIDs)

        // The same canonical IDs can get fresh protection while the view is
        // mounted. Reveal the older protected group, never hide it again.
        let protectionRevision = UUID()
        let newlyProtected = try self.receipt(span, raw: raw, displayed: displayed,
                                              revision: protectionRevision, protected: ["t0"])
        #expect(newlyProtected.hiddenDisplayedIDs.isEmpty)
        let protectEvidence = try #require(Window.Evidence.validated(
            receipt: newlyProtected, canonical: displayed, owner: owner, projectRoot: root,
            sourceRevision: protectionRevision, protectedDisplayIDs: [], confirmedBottom: true,
            searchingOrSeeking: false))
        let reopened = window.reconciled(canonical: displayed, evidence: protectEvidence)
        #expect(!reopened.hasHiddenCanonicalRows)
        #expect(reopened.presentedIDs == displayedIDs)
        #expect(reopened.revision != window.revision)
        let releaseRevision = UUID()
        let unprotectedReceipt = try self.receipt(span, raw: raw, displayed: displayed,
                                                  revision: releaseRevision, protected: [])
        let unprotectedEvidence = try #require(Window.Evidence.validated(
            receipt: unprotectedReceipt, canonical: displayed, owner: owner, projectRoot: root,
            sourceRevision: releaseRevision, protectedDisplayIDs: [], confirmedBottom: true,
            searchingOrSeeking: false))
        let unprotected = reopened.reconciled(canonical: displayed, evidence: unprotectedEvidence)
        #expect(!unprotected.hasHiddenCanonicalRows)

        // An exact row prefix proof cannot be transferred to a different
        // root/revision or manufactured from a noncontiguous display list.
        let staleRoot = Window.Evidence.validated(
            receipt: receipt, canonical: displayed, owner: owner, projectRoot: "/foreign",
            sourceRevision: revision, protectedDisplayIDs: [], confirmedBottom: true, searchingOrSeeking: false)
        let staleRevision = Window.Evidence.validated(
            receipt: receipt, canonical: displayed, owner: owner, projectRoot: root,
            sourceRevision: UUID(), protectedDisplayIDs: [], confirmedBottom: true, searchingOrSeeking: false)
        #expect(staleRoot == nil)
        #expect(staleRevision == nil)
        let noncontiguous = Span.Receipt(
            owner: receipt.owner, revision: receipt.revision, projectRoot: receipt.projectRoot,
            canonicalRawIDs: receipt.canonicalRawIDs, canonicalDisplayedIDs: receipt.canonicalDisplayedIDs,
            latestUserAnchors: receipt.latestUserAnchors, upper: receipt.upper, earlierCursor: receipt.earlierCursor,
            hiddenRawIDs: receipt.hiddenRawIDs, hiddenDisplayedIDs: ["u0", "a1-error"])
        let badPrefix = Window.Evidence.validated(
            receipt: noncontiguous, canonical: displayed, owner: owner, projectRoot: root,
            sourceRevision: revision, protectedDisplayIDs: [], confirmedBottom: true, searchingOrSeeking: false)
        #expect(badPrefix == nil)

        // The adapter and all reconciliations leave the source and persisted
        // transcript untouched, including raw hidden/folded rows.
        let after = try database.getMessagesBySession(sessionId: owner.chatID)
        #expect(after.map(\.id) == before.map(\.id))
        #expect(after.map(\.content) == before.map(\.content))
        #expect(after.map(\.reasoning) == before.map(\.reasoning))
        #expect(after.map(\.isFinished) == before.map(\.isFinished))
        #expect(ChatFeedRenderLogic.snapshot(from: raw).messages.map(\.id) == displayedIDs)
    }

    private func receipt(
        _ span: LocalDisplayHistorySpan, raw: [Message], displayed: ChatFeedSnapshot,
        revision: UUID, protected: Set<String>
    ) throws -> Span.Receipt {
        let capture = try #require(Span.capture(raw: raw, displayed: displayed, owner: owner,
                                                projectRoot: root, revision: revision, protectedIDs: protected))
        return try #require(Span.validateCanonicalTailSpan(span: span, requested: capture, current: capture))
    }
}
