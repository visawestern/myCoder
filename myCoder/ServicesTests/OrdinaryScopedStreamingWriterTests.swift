import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Ordinary attempt scoped streaming write delivery")
struct OrdinaryScopedStreamingWriterTests {
    @Test func delayedSnapshotRetainsItsOriginalWriterAndCancelledTimerCannotBorrowSuccessor() {
        var clock = 1.0
        var scheduled: [StreamingMessageWriter.ScheduledFlush] = []
        var writes: [String] = []
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Generic fallback") },
                                            clock: { clock }, schedule: { _, work in scheduled.append(work) })
        func row(_ text: String) -> Message {
            .init(id: "assistant", role: .assistant, content: text, isStreaming: true)
        }
        writer.note(row("first"), sessionID: "chat", scopedWrite: { m, _ in writes.append("A:" + m.content) })
        clock += 0.1
        writer.note(row("old pending"), sessionID: "chat", scopedWrite: { m, _ in writes.append("A:" + m.content) })
        #expect(scheduled.count == 1)
        writer.cancel(id: "assistant", sessionID: "chat")
        writer.note(row("new"), sessionID: "chat", scopedWrite: { m, _ in writes.append("B:" + m.content) })
        clock += 0.1
        writer.note(row("new pending"), sessionID: "chat", scopedWrite: { m, _ in writes.append("B:" + m.content) })
        let retired = scheduled[0]
        clock += 1
        retired()
        #expect(writes == ["A:first", "B:new"])
        writer.flushAll()
        #expect(writes == ["A:first", "B:new", "B:new pending"])
    }

    @Test func canonicallyEquivalentChatIDsHaveIndependentPendingSlots() {
        var clock = 1.0
        var writes: [(Data, String)] = []
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Generic fallback") },
                                            clock: { clock }, schedule: { _, _ in })
        let a = "é", b = "e\u{301}"
        func submit(_ session: String, _ text: String) {
            writer.note(.init(id: "same-row", role: .assistant, content: text, isStreaming: true),
                        sessionID: session, scopedWrite: { message, owner in
                            writes.append((Data(owner.utf8), message.content))
                        })
        }
        submit(a, "A initial")
        submit(b, "B initial")
        clock += 0.1
        submit(a, "A pending")
        submit(b, "B pending")
        writer.cancel(id: "same-row", sessionID: a)
        writer.flushAll()
        #expect(writes.filter { $0.0 == Data(a.utf8) }.map { $0.1 } == ["A initial"])
        #expect(writes.filter { $0.0 == Data(b.utf8) }.map { $0.1 } == ["B initial", "B pending"])
    }
}
