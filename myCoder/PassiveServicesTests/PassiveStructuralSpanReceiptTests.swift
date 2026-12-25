import Foundation
import Testing
import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Exact passive structural history span receipt")
struct PassiveStructuralSpanReceiptTests {
    private typealias Mapping = PassiveStructuralSpanReceipt
    private let owner = ChatTurnDisplayPolicy.Owner(
        windowID: UUID(), chatID: "fixture-chat", displayGeneration: UUID())
    private let revision = UUID()

    @Test("Latest ten structural requests match exact raw span and folded display IDs")
    func structuralSuffix() throws {
        let raw = transcript(groups: 12)
        let span = makeSpan(raw, startingAt: 0)
        let capture = try capture(raw)
        let result = try #require(Mapping.validate(span: span, requested: capture, current: capture))
        #expect(result.latestUserAnchors.map(\.id) == (2..<12).map { "u\($0)" })
        #expect(result.hiddenRawIDs == raw.prefix(6).map(\.id))
        let displayed = ChatFeedRenderLogic.snapshot(from: raw).messages.map(\.id)
        #expect(result.hiddenDisplayedIDs == displayed.prefix { $0 != "u2" }.map { $0 })
        #expect(result.canonicalDisplayedIDs == displayed)
        #expect(result.canonicalRawIDs == raw.map(\.id))
        #expect(result.earlierCursor == nil)
        #expect(result.upper == span.rows.last?.position)
        #expect(displayed.contains("a2-error")) // error included, not success inference
        #expect(!displayed.contains("t2")) // actual thinking-folded raw row remains in span
        let latestOnly = makeSpan(raw, startingAt: 6)
        #expect(Mapping.validateCanonicalTailSpan(span: latestOnly, requested: capture, current: capture) == nil)
    }

    @Test("A partial canonical tail is fully verified before hiding structural groups")
    func exactPartialTailCoverage() throws {
        let full = transcript(groups: 15)
        let canonical = Array(full.dropFirst(9))
        let span = makeSpan(full, startingAt: 9)
        let current = try capture(canonical)
        let result = try #require(Mapping.validateCanonicalTailSpan(span: span, requested: current, current: current))
        #expect(result.earlierCursor == span.rows.first?.position)
        #expect(result.latestUserAnchors.map(\.id) == (5..<15).map { "u\($0)" })
        #expect(result.hiddenRawIDs == canonical.prefix(6).map(\.id))
        // A disjoint retained canonical prefix is not evidence from the SQL tail.
        let disjoint = Array(full.prefix(3)) + Array(full.dropFirst(12))
        let disjointCapture = try capture(disjoint)
        #expect(Mapping.validateCanonicalTailSpan(span: span,
                                                 requested: disjointCapture, current: disjointCapture) == nil)
    }

    @Test("Unmeasured ownership, stale payload, missing interior or newer tail do not authorize hiding")
    func staleAndMissingRejected() throws {
        let raw = transcript(groups: 12)
        let span = makeSpan(raw, startingAt: 0)
        let requested = try capture(raw)
        var changed = raw
        changed[8].content = "A new same-ID answer"
        let sameRevisionDifferentText = try capture(changed)
        #expect(Mapping.validate(span: span, requested: requested, current: sameRevisionDifferentText) == nil)
        let changedRevision = try capture(raw, revision: UUID())
        #expect(Mapping.validate(span: span, requested: requested, current: changedRevision) == nil)
        let changedRoot = try capture(raw, root: "/other")
        #expect(Mapping.validate(span: span, requested: requested, current: changedRoot) == nil)
        let foreignOwner = ChatTurnDisplayPolicy.Owner(
            windowID: UUID(), chatID: owner.chatID, displayGeneration: owner.displayGeneration)
        let changedOwner = try capture(raw, owner: foreignOwner)
        #expect(Mapping.validate(span: span, requested: requested, current: changedOwner) == nil)
        var missing = raw
        missing.remove(at: 8)
        let incomplete = try capture(missing)
        #expect(Mapping.validate(span: span, requested: incomplete, current: incomplete) == nil)
        let newer = raw + [Message(id: "new-local-user", role: .user, content: "Unsaved")]
        let newCapture = try capture(newer)
        #expect(Mapping.validate(span: span, requested: newCapture, current: newCapture) == nil)
        let reversed = Array(span.rows.reversed())
        let badOrder = LocalDisplayHistorySpan(sessionID: owner.chatID, rows: reversed,
            upper: span.upper, upperIsExclusive: false, earlierCursor: span.earlierCursor)
        #expect(Mapping.validate(span: badOrder, requested: requested, current: requested) == nil)
        let foreignSpan = LocalDisplayHistorySpan(sessionID: "foreign", rows: span.rows,
            upper: span.upper, upperIsExclusive: false, earlierCursor: span.earlierCursor)
        #expect(Mapping.validate(span: foreignSpan, requested: requested, current: requested) == nil)
        let middle = LocalDisplayHistorySpan(sessionID: owner.chatID, rows: span.rows,
            upper: span.upper, upperIsExclusive: true, earlierCursor: span.earlierCursor)
        #expect(Mapping.validate(span: middle, requested: requested, current: requested) == nil)
    }

    @Test("Protected old whole groups and an unanchored prefix stay in the passive display")
    func protectedAndUnanchored() throws {
        let raw = transcript(groups: 12)
        let span = makeSpan(raw, startingAt: 0)
        let protectedFirst = try capture(raw, protected: ["a0-error"])
        let first = try #require(Mapping.validate(span: span, requested: protectedFirst, current: protectedFirst))
        #expect(first.hiddenRawIDs.isEmpty)
        let protectedSecond = try capture(raw, protected: ["t1"])
        let second = try #require(Mapping.validate(span: span, requested: protectedSecond, current: protectedSecond))
        #expect(second.hiddenRawIDs == raw.prefix(3).map(\.id))
        #expect(second.hiddenDisplayedIDs.contains("u0") && !second.hiddenDisplayedIDs.contains("u1"))
        var live = raw
        live[2].setStreaming(true)
        let streaming = try capture(live)
        let third = try #require(Mapping.validate(span: span, requested: streaming, current: streaming))
        #expect(third.hiddenRawIDs.isEmpty)
        let unanchored = [Message(id: "prefix", role: .assistant, content: "Unknown preceding reply")] + raw
        let current = try capture(unanchored)
        let fullUnanchored = makeSpan(unanchored, startingAt: 0)
        let fourth = try #require(Mapping.validate(span: fullUnanchored, requested: current, current: current))
        #expect(fourth.hiddenRawIDs.isEmpty)
    }

    @Test("Short full transcript has no hidden prefix and malformed display/raw identity is denied")
    func shortAndInvalidProjection() throws {
        let raw = transcript(groups: 4)
        let span = makeSpan(raw, startingAt: 0)
        let current = try capture(raw)
        let result = try #require(Mapping.validate(span: span, requested: current, current: current))
        #expect(result.latestUserAnchors.count == 4 && result.hiddenRawIDs.isEmpty)
        let badDisplay = ChatFeedRenderLogic.snapshot(from: Array(raw.dropFirst()))
        #expect(Mapping.capture(raw: raw, displayed: badDisplay, owner: owner, projectRoot: "/fixture", revision: revision,
                                protectedIDs: []) == nil)
        #expect(Mapping.capture(raw: raw + [raw[0]], displayed: ChatFeedRenderLogic.snapshot(from: raw),
                                owner: owner, projectRoot: "/fixture", revision: revision, protectedIDs: []) == nil)
        #expect(Mapping.capture(raw: raw, displayed: ChatFeedRenderLogic.snapshot(from: raw),
                                owner: owner, projectRoot: "/fixture", revision: revision, protectedIDs: ["unknown-protected"]) == nil)
    }

    private func capture(
        _ raw: [Message], owner: ChatTurnDisplayPolicy.Owner? = nil,
        revision: UUID? = nil, root: String = "/fixture", protected: Set<String> = []
    ) throws -> Mapping.Capture {
        try #require(Mapping.capture(raw: raw, displayed: ChatFeedRenderLogic.snapshot(from: raw),
                                     owner: owner ?? self.owner, projectRoot: root, revision: revision ?? self.revision,
                                     protectedIDs: protected))
    }

    private func transcript(groups: Int) -> [Message] {
        (0..<groups).flatMap { index in
            // Structural user anchors count even with empty user text, error,
            // interrupted/unfinished reply. Timestamp intentionally differs from DB.
            let timestamp = Date(timeIntervalSince1970: 1_900_000_000 + Double(index))
            return [
                Message(id: "u\(index)", role: .user, content: index == 2 ? "" : "Question \(index)",
                        timestamp: timestamp),
                Message(id: "t\(index)", role: .assistant, content: "", reasoning: "Reasoning \(index)",
                        isFinished: true, timestamp: timestamp),
                Message(id: "a\(index)-error", role: .assistant, content: "Error \(index)",
                        isFinished: index != 2, wasInterrupted: index == 3, timestamp: timestamp)
            ]
        }
    }

    private func makeSpan(_ raw: [Message], startingAt start: Int) -> LocalDisplayHistorySpan {
        let rows = raw.enumerated().dropFirst(start).map { index, message in
            let role = message.role == .user ? "user" : (message.role == .assistant ? "assistant" : "system")
            return LocalDisplayHistorySpanRow(
                position: LocalDisplayHistoryPosition(id: message.id, createdAt: 1_700_000_000,
                                                      rowID: Int64(index + 1)),
                sessionID: owner.chatID, role: role, content: message.content,
                reasoning: message.reasoning.isEmpty ? nil : message.reasoning,
                persistedIsFinished: message.isFinished, modelID: nil, providerID: nil,
                promptTokens: nil, completionTokens: nil, costUSD: nil, metadata: nil)
        }
        return LocalDisplayHistorySpan(sessionID: owner.chatID, rows: rows,
            upper: rows.last?.position, upperIsExclusive: false,
            earlierCursor: start > 0 ? rows.first?.position : nil)
    }
}
