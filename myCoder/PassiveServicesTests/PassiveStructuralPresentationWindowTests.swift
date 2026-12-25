import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServices

@Suite("Structural passive presentation window")
struct PassiveStructuralPresentationWindowTests {
    private typealias Window = PassiveChatPresentationWindow
    private let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "fixture", displayGeneration: UUID())
    private let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("Latest ten structural requests include errors and the unfinished chain, without changing canonical values")
    func exactStructuralSuffix() {
        let source = feed(groups: 12)
        let ids = source.messages.map(\.id)
        let window = Window(canonical: source, evidence: evidence(source))
        #expect(window.hiddenPrefixCount == 6)
        #expect(window.presentedIDs == Array(ids.dropFirst(6)))
        let presented = window.presentation(canonical: source, owner: owner)
        #expect(presented.messages.map(\.id) == window.presentedIDs)
        #expect(presented.messages.filter { $0.role == .user }.count == 10)
        #expect(presented.messages.contains { $0.content == "Synthetic error" })
        #expect(presented.messages.last?.isFinished == false)
        #expect(presented.messages.map(\.content) == source.messages.dropFirst(6).map(\.content))
        #expect(presented.messages.map(\.timestamp) == source.messages.dropFirst(6).map(\.timestamp))
        #expect(presented.messages.map(\.reasoning) == source.messages.dropFirst(6).map(\.reasoning))
        #expect(presented.messages.map { $0.parts.map(\.id) } == source.messages.dropFirst(6).map { $0.parts.map(\.id) })
        #expect(presented.pairKeys == source.pairKeys)
        #expect(presented.lastMessageID == source.lastMessageID)
        #expect(presented.separators.first == .some(nil))
        #expect(presented.separators.dropFirst().elementsEqual(source.separators.dropFirst(7)))
        #expect(source.messages.map(\.id) == ids)
    }

    @Test("Absent or mismatched proof, protected prefix, missing chain, and unanchored rows show all")
    func conservativeFallback() {
        let source = feed(groups: 12)
        let invalid = [
            evidence(source, verified: false),
            evidence(source, bottom: false),
            evidence(source, seeking: true),
            evidence(source, protected: ["user-0"]),
            evidence(source, retained: Array(source.messages.dropFirst(7).map(\.id))),
            evidence(source, retained: Array(source.messages.dropFirst(9).map(\.id))),
            evidence(source, canonicalIDs: Array(source.messages.reversed().map(\.id))),
            evidence(source, retained: ["missing", "user-2"])
        ]
        for proof in invalid {
            let window = Window(canonical: source, evidence: proof)
            #expect(!window.hasHiddenCanonicalRows)
            #expect(window.presentation(canonical: source, owner: owner).messages.map(\.id) == source.messages.map(\.id))
        }
        let rawPrefix = Message(id: "unanchored", role: .assistant, content: "unknown prefix", isFinished: true,
                                timestamp: epoch.addingTimeInterval(-1))
        let withPrefix = ChatFeedRenderLogic.snapshot(from: [rawPrefix] + source.messages)
        #expect(!Window(canonical: withPrefix, evidence: evidence(withPrefix)).hasHiddenCanonicalRows)
        let long = feed(groups: 12, longLastChain: true)
        let canonicalTail = ChatFeedRenderLogic.snapshot(from: Array(long.messages.suffix(60)))
        // The stable ten-anchor result is longer than canonical active rows.
        // No rendering of DB-only interactive rows or hidden unknown prefix.
        let proof = evidence(canonicalTail, retained: evidence(long).retainedDisplayIDs, verified: false)
        #expect(!Window(canonical: canonicalTail, evidence: proof).hasHiddenCanonicalRows)
        let duplicates = ChatFeedRenderLogic.snapshot(from: source.messages + [source.messages[0]])
        let invalidIDs = Window(canonical: duplicates, evidence: evidence(duplicates))
        #expect(!invalidIDs.hasHiddenCanonicalRows)
        #expect(invalidIDs.navigationTicket(targetID: "user-0") == nil)
    }

    @Test("A protected older group can retain more than ten anchors in the exact proven suffix")
    func protectedOlderGroupIsRetained() {
        let source = feed(groups: 13)
        // The full canonical receipt authorized only the first complete
        // structural group to hide; protection retained group 1 and all
        // intervening groups, even though latest-ten begins at group 3.
        let safeSuffix = source.messages.dropFirst(3).map(\.id)
        let state = Window(canonical: source, evidence: evidence(source, retained: safeSuffix, protected: ["user-1"]))
        #expect(state.hiddenPrefixCount == 3)
        let presented = state.presentation(canonical: source, owner: owner)
        #expect(presented.messages.filter { $0.role == .user }.count == 12)
        #expect(presented.messages.first?.id == "user-1")
        #expect(presented.pairKeys == source.pairKeys)
    }

    @Test("Hidden resident groups reveal before navigation ticket can match actual publication")
    func twoPhaseReveal() throws {
        let source = feed(groups: 12)
        var state = Window(canonical: source, evidence: evidence(source))
        let originalRevision = state.revision
        #expect(state.planTarget("answer-0-b", owner: owner, revision: originalRevision,
                                 preserving: nil) == .needsVisibleAnchor)
        #expect(state.planTarget("not-in-canonical", owner: owner, revision: originalRevision,
                                 preserving: "user-2") == .requiresCanonicalSeek)
        let previous = try #require(state.planOlderTurns(owner: owner, revision: originalRevision,
                                                         preserving: "user-2"))
        #expect(previous.insertedIDs == ["user-1", "answer-1-a", "answer-1-b"])
        #expect(previous.preserveVisibleAnchorID == "user-2")
        #expect(state.hiddenPrefixCount == 6)
        let committedPrevious = state.commit(previous)
        #expect(committedPrevious)
        #expect(state.hiddenPrefixCount == 3)
        let stalePrevious = state.commit(previous)
        #expect(!stalePrevious)
        guard case .reveal(let target) = state.planTarget("answer-0-b", owner: owner, revision: state.revision,
                                                         preserving: "user-1") else {
            Issue.record("Expected actual prefix reveal")
            return
        }
        #expect(target.insertedIDs == ["user-0", "answer-0-a", "answer-0-b"])
        #expect(state.navigationTicket(targetID: "answer-0-b") == nil)
        let previousIDs = state.presentedIDs
        let committedTarget = state.commit(target)
        #expect(committedTarget)
        let ticket = try #require(state.navigationTicket(targetID: "answer-0-b"))
        let foreign = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: owner.chatID,
                                                  displayGeneration: owner.displayGeneration)
        #expect(!state.mayNavigate(ticket, publishedOwner: foreign, publishedRevision: state.revision,
                                   publishedIDs: state.presentedIDs))
        #expect(!state.mayNavigate(ticket, publishedOwner: owner, publishedRevision: originalRevision,
                                   publishedIDs: state.presentedIDs))
        #expect(!state.mayNavigate(ticket, publishedOwner: owner, publishedRevision: state.revision,
                                   publishedIDs: previousIDs))
        #expect(state.mayNavigate(ticket, publishedOwner: owner, publishedRevision: state.revision,
                                  publishedIDs: state.presentedIDs))
        #expect(state.presentation(canonical: source, owner: owner).separators == source.separators)
    }

    @Test("Explicit navigation reveals hidden resident target without manufacturing a reader anchor")
    func explicitTargetReveal() throws {
        let source = feed(groups: 12)
        var state = Window(canonical: source, evidence: evidence(source))
        let previousOwner = state.owner
        let previous = state.revision
        let previousIDs = state.presentedIDs
        guard case .reveal(let plan) = state.planExplicitTarget(
            "answer-0-b", owner: previousOwner, revision: previous) else {
            Issue.record("Expected explicit target reveal")
            return
        }
        #expect(plan.preserveVisibleAnchorID == nil)
        #expect(plan.insertedIDs == Array(source.messages.prefix(6).map(\.id)))
        #expect(state.navigationTicket(targetID: "answer-0-b") == nil)
        let committed = state.commit(plan)
        #expect(committed)
        let ticket = try #require(state.navigationTicket(targetID: "answer-0-b"))
        #expect(!state.mayNavigate(ticket, publishedOwner: previousOwner, publishedRevision: previous,
                                   publishedIDs: previousIDs))
        #expect(!state.mayNavigate(ticket, publishedOwner: previousOwner, publishedRevision: state.revision,
                                   publishedIDs: previousIDs))
        #expect(state.mayNavigate(ticket, publishedOwner: previousOwner, publishedRevision: state.revision,
                                  publishedIDs: state.presentedIDs))
        #expect(state.presentation(canonical: source, owner: previousOwner).messages.map(\.id)
                == source.messages.map(\.id))
    }

    @Test("Revision stable for unchanged presentation; no re-hide after reveal or owner/row changes")
    func monotoneReconciliation() throws {
        let source = feed(groups: 12)
        var state = Window(canonical: source, evidence: evidence(source))
        let older = try #require(state.planOlderTurns(owner: owner, revision: state.revision,
                                                       preserving: "user-2"))
        let committedOlder = state.commit(older)
        #expect(committedOlder)
        let ticket = try #require(state.navigationTicket(targetID: "user-1"))
        let same = state.reconciled(canonical: source, evidence: evidence(source))
        #expect(same.revision == state.revision)
        #expect(same.mayNavigate(ticket, publishedOwner: owner, publishedRevision: same.revision,
                                 publishedIDs: same.presentedIDs))
        let appended = feed(groups: 13)
        let next = same.reconciled(canonical: appended, evidence: evidence(appended))
        #expect(next.hiddenPrefixCount == 3)
        #expect(next.presentedIDs.starts(with: state.presentedIDs))
        #expect(!next.mayNavigate(ticket, publishedOwner: owner, publishedRevision: next.revision,
                                  publishedIDs: next.presentedIDs))
        let protection = next.reconciled(canonical: appended, evidence: evidence(appended, protected: ["user-0"]))
        #expect(!protection.hasHiddenCanonicalRows)
        #expect(!protection.reconciled(canonical: appended, evidence: evidence(appended)).hasHiddenCanonicalRows)
        let deleted = ChatFeedRenderLogic.snapshot(from: Array(appended.messages.dropFirst()))
        #expect(!next.reconciled(canonical: deleted, evidence: evidence(deleted)).hasHiddenCanonicalRows)
        let reordered = ChatFeedRenderLogic.snapshot(from: Array(appended.messages.reversed()))
        #expect(!next.reconciled(canonical: reordered, evidence: evidence(reordered)).hasHiddenCanonicalRows)
    }

    private func feed(groups: Int, longLastChain: Bool = false) -> ChatFeedSnapshot {
        let messages = (0..<groups).flatMap { index -> [Message] in
            let t = epoch.addingTimeInterval(Double(index * 180))
            var rows = [
                Message(id: "user-\(index)", role: .user, content: "Question \(index)", isFinished: true, timestamp: t),
                Message(id: "answer-\(index)-a", role: .assistant,
                        content: index == 4 ? "Synthetic error" : "First \(index)",
                        isFinished: true, timestamp: t.addingTimeInterval(6))
            ]
            if longLastChain && index == groups - 1 {
                rows += (0..<80).map { n in
                    Message(id: "long-\(n)", role: .assistant, content: "Long \(n)", isFinished: true,
                            timestamp: t.addingTimeInterval(Double(n + 7)))
                }
            } else {
                rows.append(Message(id: "answer-\(index)-b", role: .assistant, content: "Second \(index)",
                                    parts: [.text("Second \(index)")], isFinished: index != groups - 1,
                                    timestamp: t.addingTimeInterval(12)))
            }
            return rows
        }
        return ChatFeedRenderLogic.snapshot(from: messages)
    }

    private func evidence(_ source: ChatFeedSnapshot, retained: [String]? = nil, verified: Bool = true,
                          bottom: Bool = true, seeking: Bool = false, protected: Set<String> = [],
                          canonicalIDs: [String]? = nil) -> Window.Evidence {
        let starts = source.messages.indices.filter { source.messages[$0].role == .user }
        let lower = starts.suffix(Window.structuralRequestLimit).first ?? 0
        return Window.Evidence(owner: owner, canonicalDisplayIDs: canonicalIDs ?? source.messages.map(\.id),
                               retainedDisplayIDs: retained ?? source.messages.dropFirst(lower).map(\.id),
                               protectedDisplayIDs: protected, exactStoredSuffixConfirmed: verified,
                               confirmedBottom: bottom, searchingOrSeeking: seeking)
    }
}
