import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

extension OrdinaryLocalHistoryIntegrationTests {
    @Test("Generic continuation after Stop and reopen receives the unchanged old result and reads only the next directory")
    func genericResumeUsesOldReadAndExecutesOnlyNextStep() async throws {
        let f = try Fixture(allowNextStep: true)
        defer { f.cleanup() }
        let next = f.project.appendingPathComponent("next-step", isDirectory: true)
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: false)
        try Data().write(to: next.appendingPathComponent("next.fixture"))

        let taskText = "List snapshots, then list next-step."
        let (oldTurn, old) = try await f.prepare(id: "resume-old", text: taskText)
        let (host1, session1, transport1, fallback1) = f.makeTransport(prepared: old,
            steps: [.response(try sseTool("known-old-read")), .hold])
        defer { session1.invalidateAndCancel(); Wire.remove(host1) }
        let pending = Task { try await f.run(oldTurn, prepared: old, transport: transport1) }
        defer { pending.cancel() }
        for _ in 0..<200 {
            if Wire.bodies(host1).count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let before = Wire.bodies(host1)
        try #require(before.count == 2)
        let prefix = try messages(before[0])
        let afterRead = try messages(before[1])
        #expect(prefix == (try wirePrefix(old)))
        #expect(Array(afterRead.prefix(prefix.count)) == prefix)
        #expect(afterRead.last?["tool_call_id"]?.stringValue == "known-old-read")
        #expect(afterRead.last?["content"]?.stringValue == "one.fixture")
        #expect(f.reads.paths.withLock { $0 } == [f.project.path + "/snapshots"])

        _ = f.store.stopAssistantReply(for: oldTurn, phases: f.phases, streamingText: "",
            placeholder: "STOPPED_BEFORE_NEXT_STEP", finish: { f.phases.move(to: .cancelled, for: $0) })
        #expect(f.phases.phase(for: f.owner.sessionID) == .cancelled)
        pending.cancel()
        await #expect(throws: (any Error).self) { try await pending.value }
        let stopped = try f.snapshot(old)
        let oldReceipt = try #require(stopped.recordedTurns.last)
        #expect(oldReceipt.isCurrent && oldReceipt.turn.state == .interrupted)
        let oldReads = try physicalReceipts(oldReceipt.turn)
        #expect(Set(oldReads.keys) == ["known-old-read"])
        #expect(nativeResults(oldReceipt.turn).map(\.wireText) == ["one.fixture"])
        #expect(fallback1.attempts.withLock { $0 } == 0)
        f.store.unbindOrdinaryWirePresentation(old.binding)

        // No fixture mutation after Stop. Reopening discards live runtime and
        // retains the actual old result as history, not approval to replay it.
        f.reopen()
        let continuation = "Continue."
        let (newTurn, resumed) = try await f.prepare(id: "resume-new", text: continuation)
        let (host2, session2, transport2, fallback2) = f.makeTransport(prepared: resumed, steps: [
            .response(try sseTool("new-step-read", path: "next-step")),
            .response(try sseFinal("Both directories checked."))
        ])
        defer { session2.invalidateAndCancel(); Wire.remove(host2) }
        let complete = try await f.run(newTurn, prepared: resumed, transport: transport2)
        #expect(complete == .finalAnswer)
        let saved = try f.finish(newTurn, prepared: resumed, final: "Both directories checked.")
        let bodies = Wire.bodies(host2)
        try #require(bodies.count == 2)
        let start = try messages(bodies[0])
        let afterNext = try messages(bodies[1])
        #expect(start == (try wirePrefix(resumed)))
        #expect(Array(start.prefix(prefix.count)) == prefix)
        #expect(start.last?["content"]?.stringValue == continuation)
        #expect(start.contains { row in
            guard let text = row["content"]?.stringValue else { return false }
            return text.hasPrefix("[myCoder host record:") && text.contains("known-old-read") && text.contains("one.fixture")
        })
        #expect(start.contains { $0["content"]?.stringValue == "STOPPED_BEFORE_NEXT_STEP" })
        #expect(!start.contains { $0["tool_call_id"]?.stringValue == "known-old-read"
            || $0["tool_calls"]?.arrayValue?.contains { $0["id"]?.stringValue == "known-old-read" } == true
            || $0["content"]?.stringValue?.contains("FOREIGN_CHAT_NEVER_ON_WIRE") == true })
        #expect(Array(afterNext.prefix(start.count)) == start)
        #expect(afterNext.last?["tool_call_id"]?.stringValue == "new-step-read")
        #expect(afterNext.last?["content"]?.stringValue == "next.fixture")
        #expect(f.reads.paths.withLock { $0 } == [f.project.path + "/snapshots", f.project.path + "/next-step"])
        #expect(fallback2.attempts.withLock { $0 } == 0)
        #expect(saved.recordedTurns.map { $0.turn.state } == [.interrupted, .completed])
        let reopenedOld = try #require(saved.recordedTurns.first)
        #expect(reopenedOld.isCurrent && reopenedOld.turn.owner.attemptID == oldReceipt.turn.owner.attemptID)
        #expect(reopenedOld.revision == oldReceipt.revision && reopenedOld.bodyRevision == oldReceipt.bodyRevision)
        #expect(try physicalReceipts(reopenedOld.turn) == oldReads)
        let newReceipt = try #require(saved.recordedTurns.last)
        let newReads = try physicalReceipts(newReceipt.turn)
        #expect(Set(newReads.keys) == ["new-step-read"])
        #expect(nativeResults(newReceipt.turn).map(\.wireText) == ["next.fixture"])
        #expect(saved.entries.last?.record.content == "Both directories checked.")
    }
}
