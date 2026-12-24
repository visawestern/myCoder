import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// The new map is exclusively for cache seeding, never for history or display
/// identity itself. Compare the exact existing full-map oracle.
@Suite("Sparse passive prewarm pair keys")
struct RenderedPrewarmPairKeyTests {
    private func message(_ id: String, role: MessageRole) -> Message {
        Message(id: id, role: role, content: "synthetic \(id)")
    }

    @Test("Sparse keys keep the actual earlier anchor, orphan keys, and duplicate last assignment")
    func sparseProjectionMatchesFullIndex() {
        let messages = [
            message("orphan", role: .assistant),
            message("system-prefix", role: .system),
            message("u1", role: .user),
            message("a1", role: .assistant),
            message("duplicate", role: .assistant),
            message("u2", role: .user),
            message("a2", role: .assistant),
            message("duplicate", role: .assistant),
            message("u3", role: .user),
            message("a3", role: .assistant),
            message("a4", role: .assistant),
            message("a5", role: .assistant),
            message("a6", role: .assistant),
            message("a7", role: .assistant)
        ]
        let candidates: Set<String> = ["orphan", "a1", "duplicate", "a7", "absent"]
        let full = ChatPairIndexLogic.pairKeys(for: messages)
        let projected = ChatPairIndexLogic.prewarmPairKeys(for: messages, candidateIDs: candidates)
        #expect(projected == full.filter { candidates.contains($0.key) })
        #expect(projected.count == 4)
        #expect(projected["orphan"] == ChatPairIndexLogic.stableKey("orphan"))
        #expect(projected["a1"] == ChatPairIndexLogic.stableKey("u1"))
        #expect(projected["duplicate"] == ChatPairIndexLogic.stableKey("u2"))
        #expect(projected["a7"] == ChatPairIndexLogic.stableKey("u3"))
    }

    @Test("Small/dense batches retain normal map, empty candidates need no map")
    func denseAndEmpty() {
        let messages = (0..<11).map { index in
            message("m\(index)", role: index.isMultiple(of: 3) ? .user : .assistant)
        }
        let candidates = Set(messages.suffix(8).map(\.id))
        let full = ChatPairIndexLogic.pairKeys(for: messages)
        #expect(ChatPairIndexLogic.prewarmPairKeys(for: messages, candidateIDs: candidates) == full)
        #expect(ChatPairIndexLogic.prewarmPairKeys(for: messages, candidateIDs: [String]()).isEmpty)
        #expect(ChatPairIndexLogic.prewarmPairKeys(for: [], candidateIDs: candidates).isEmpty)
    }

    @Test("Report old full-map preparation versus current passive key projection")
    func comparePreparation() {
        let clock = ContinuousClock()
        for count in [11, 60, 4_000] {
            let messages = (0..<count).map { index in
                message("m-\(index)", role: index.isMultiple(of: 5) ? .user : .assistant)
            }
            // Bounded background prewarm prepares at most 120 cache rows.
            // Both paths receive prebuilt feed/IDs; the new path includes its
            // actual membership-set allocation when sparse. No parsing/layout is timed.
            let candidateIDs = messages.suffix(120).map(\.id)
            let candidateSet = Set(candidateIDs)
            let expected = ChatPairIndexLogic.pairKeys(for: messages)
            let selectedExpected = expected.filter { candidateSet.contains($0.key) }
            for sample in 0..<4 {
                for before in sample.isMultiple(of: 2) ? [true, false] : [false, true] {
                    let start = clock.now
                    let keys = before
                        ? ChatPairIndexLogic.pairKeys(for: messages)
                        : ChatPairIndexLogic.prewarmPairKeys(for: messages, candidateIDs: candidateIDs)
                    let elapsed = start.duration(to: clock.now)
                    #expect(keys.filter { candidateSet.contains($0.key) } == selectedExpected)
                    #expect(keys.count == (before || candidateIDs.count >= count / 2 ? count : candidateIDs.count))
                    print("P01_PREWARM_KEYS rows=\(count) candidate_ids=\(candidateIDs.count) " +
                          "sample=\(sample + 1) variant=\(before ? "before" : "after") " +
                          "keys=\(keys.count) duration=\(elapsed)")
                }
            }
        }
    }
}
