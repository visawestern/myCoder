import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Стриминг раньше писал в БД на КАЖДЫЙ чанк: `saveMessage` делает INSERT
/// сообщения + DELETE всех parts + повторную вставку + обновление FTS, и всё
/// это на главном потоке. Десятки тяжёлых транзакций в секунду вызывали
/// «прыгающий чат». Промежуточные состояния должны жить в памяти, в БД
/// уходит не более одной записи за интервал плюс обязательный финал.
@MainActor
@Suite("Стриминг: троттлинг записи в БД")
struct StreamingMessageWriterTests {

    private final class Clock {
        var now: TimeInterval = 100
    }

    @MainActor
    private final class Scheduler {
        private struct Job {
            let clock: Clock
            let deadline: TimeInterval
            let work: StreamingMessageWriter.ScheduledFlush
        }

        private var pending: [Job] = []
        private(set) var scheduledCount = 0

        func enqueue(after delay: TimeInterval, clock: Clock, work: @escaping StreamingMessageWriter.ScheduledFlush) {
            scheduledCount += 1
            pending.append(Job(clock: clock, deadline: clock.now + delay, work: work))
        }

        func fire() {
            guard let next = pending.indices.min(by: { pending[$0].deadline < pending[$1].deadline }) else { return }
            let job = pending.remove(at: next)
            job.clock.now = max(job.clock.now, job.deadline)
            job.work()
        }
    }

    private final class Spy {
        struct Write: Equatable {
            let id: String
            let content: String
            let sessionID: String
        }
        var writes: [Write] = []
        var interruptions: [Write] = []

        func record(_ message: Message, sessionID: String) {
            let write = Write(id: message.id, content: message.content, sessionID: sessionID)
            writes.append(write)
            if message.wasInterrupted { interruptions.append(write) }
        }
    }

    private func makeWriter(_ spy: Spy, _ clock: Clock, _ scheduler: Scheduler) -> StreamingMessageWriter {
        StreamingMessageWriter(
            write: { spy.record($0, sessionID: $1) },
            clock: { clock.now },
            schedule: { delay, work in scheduler.enqueue(after: delay, clock: clock, work: work) }
        )
    }

    private func streaming(_ content: String) -> Message {
        Message(id: "live", role: .assistant, content: content, isStreaming: true)
    }

    @Test("Не-стриминговое изменение пишется сразу")
    func nonStreamingWritesImmediately() {
        let spy = Spy()
        let writer = StreamingMessageWriter(
            write: { spy.record($0, sessionID: $1) },
            schedule: { _, _ in Issue.record("Non-streaming updates must not schedule a timer") }
        )
        writer.note(Message(id: "m", role: .user, content: "готово"), sessionID: "s1")
        #expect(spy.writes == [Spy.Write(id: "m", content: "готово", sessionID: "s1")])
    }

    @Test("Сорок чанков за один интервал дают одну запись и один отложенный сброс")
    func chunksAreCoalesced() {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        let writer = makeWriter(spy, clock, scheduler)
        for index in 0..<40 {
            writer.note(streaming("chunk\(index)"), sessionID: "s1")
        }
        #expect(spy.writes.count == 1)
        #expect(spy.writes.first?.content == "chunk0")
        // Один таймер на весь пачку, а не по таймеру на чанк.
        #expect(scheduler.scheduledCount == 1)

        scheduler.fire()
        #expect(spy.writes.count == 2)
        #expect(spy.writes.last?.content == "chunk39")
    }

    @Test("Финальный чанк сбрасывается сразу и не порождает лишнюю запись")
    func finishedChunkFlushesImmediately() {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        let writer = makeWriter(spy, clock, scheduler)
        writer.note(streaming("a"), sessionID: "s1")
        writer.note(streaming("ab"), sessionID: "s1")
        writer.note(
            Message(id: "live", role: .assistant, content: "abc",
                    isStreaming: false, isFinished: true),
            sessionID: "s1"
        )
        #expect(spy.writes.last?.content == "abc")
        scheduler.fire()
        #expect(spy.writes.count == 2)
    }

    @Test("Интервал истёк — следующий чанк пишется немедленно")
    func intervalBoundaryAllowsWrite() {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        let writer = makeWriter(spy, clock, scheduler)
        writer.note(streaming("a"), sessionID: "s1")
        writer.note(streaming("ab"), sessionID: "s1")
        #expect(spy.writes.count == 1)

        clock.now += StreamingWritePolicy.interval + 0.01
        writer.note(streaming("abc"), sessionID: "s1")
        #expect(spy.writes.count == 2)
        #expect(spy.writes.last?.content == "abc")
    }

    @Test("Отмена удаляет отложенную запись")
    func cancelDropsPendingWrite() {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        let writer = makeWriter(spy, clock, scheduler)
        writer.note(streaming("a"), sessionID: "s1")
        writer.note(streaming("ab"), sessionID: "s1")
        writer.cancel(id: "live", sessionID: "s1")
        scheduler.fire()
        #expect(spy.writes.count == 1)
    }

    @Test("Matching IDs in different chats retain independently queued snapshots")
    func coalescingKeepsBothChatSnapshots() {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        let writer = makeWriter(spy, clock, scheduler)
        writer.note(streaming("a0"), sessionID: "a")
        writer.note(streaming("b0"), sessionID: "b")
        writer.note(streaming("a1"), sessionID: "a")
        writer.note(streaming("b1"), sessionID: "b")
        #expect(scheduler.scheduledCount == 1)

        scheduler.fire()

        #expect(spy.writes.filter { $0.sessionID == "a" }.map(\.content) == ["a0", "a1"])
        #expect(spy.writes.filter { $0.sessionID == "b" }.map(\.content) == ["b0", "b1"])
    }

    @Test("Cancelling one chat leaves the other chat's same-ID pending snapshot")
    func cancellationKeepsOtherChatSnapshot() {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        let writer = makeWriter(spy, clock, scheduler)
        writer.note(streaming("a0"), sessionID: "a")
        writer.note(streaming("b0"), sessionID: "b")
        writer.note(streaming("a1"), sessionID: "a")
        writer.note(streaming("b1"), sessionID: "b")
        writer.cancel(id: "live", sessionID: "a")

        scheduler.fire()

        #expect(spy.writes.filter { $0.sessionID == "a" }.map(\.content) == ["a0"])
        #expect(spy.writes.filter { $0.sessionID == "b" }.map(\.content) == ["b0", "b1"])
    }

    @Test("A trailing timer writes only keys that reached their own write deadline")
    func staggeredKeysRetainTheirIndividualWriteIntervals() {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        let writer = makeWriter(spy, clock, scheduler)
        writer.note(streaming("a0"), sessionID: "a")
        clock.now += 0.08
        writer.note(streaming("a1"), sessionID: "a")
        clock.now += 0.26
        writer.note(streaming("b0"), sessionID: "b")
        clock.now += 0.001
        writer.note(streaming("b1"), sessionID: "b")

        scheduler.fire()
        #expect(spy.writes.map(\.content) == ["a0", "b0", "a1"])
        #expect(scheduler.scheduledCount == 2)
        let firstDeadline = clock.now
        scheduler.fire()
        #expect(spy.writes.map(\.content) == ["a0", "b0", "a1", "b1"])
        #expect(clock.now - firstDeadline > 0.33)
    }

    @Test("A blocking storage write does not backdate the next row in the same batch")
    func slowWriteDoesNotBackdateTheNextRow() throws {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        var pauseNextWrite = false
        let writer = StreamingMessageWriter(
            write: { message, sessionID in
                spy.record(message, sessionID: sessionID)
                if pauseNextWrite {
                    pauseNextWrite = false
                    clock.now += 0.5
                }
            },
            clock: { clock.now },
            schedule: { delay, work in scheduler.enqueue(after: delay, clock: clock, work: work) }
        )
        for sessionID in ["a", "b"] {
            writer.note(streaming("start"), sessionID: sessionID)
            writer.note(streaming("partial"), sessionID: sessionID)
        }

        pauseNextWrite = true
        scheduler.fire()
        let slowerRow = try #require(spy.writes.last)
        writer.note(streaming("latest"), sessionID: slowerRow.sessionID)

        #expect(spy.writes.last == slowerRow)
        scheduler.fire()
        #expect(spy.writes.last == Spy.Write(id: "live", content: "latest", sessionID: slowerRow.sessionID))
    }

    @Test("Stop replaces its own queued snapshot without advancing the other chat's write")
    func stopFlushesOnlyItsOwnRow() {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        let writer = makeWriter(spy, clock, scheduler)
        writer.note(streaming("a0"), sessionID: "a")
        writer.note(streaming("b0"), sessionID: "b")
        writer.note(streaming("a partial"), sessionID: "a")
        writer.note(streaming("b partial"), sessionID: "b")

        var stopped = streaming("a stopped")
        stopped.finishInterrupted()
        writer.note(stopped, sessionID: "a")

        #expect(spy.writes.map(\.content) == ["a0", "b0", "a stopped"])
        #expect(spy.interruptions == [Spy.Write(id: "live", content: "a stopped", sessionID: "a")])
        #expect(scheduler.scheduledCount == 1)
        scheduler.fire()
        #expect(spy.writes.map(\.content) == ["a0", "b0", "a stopped", "b partial"])
        #expect(spy.writes.last?.sessionID == "b")
    }

    @Test("An old callback cannot drain the next batch after Stop, cancel or an explicit flush",
          arguments: ["stop", "cancel", "flush"])
    func staleTimerCannotDrainNextBatch(path: String) {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        let writer = makeWriter(spy, clock, scheduler)
        writer.note(streaming("a0"), sessionID: "a")
        writer.note(streaming("a partial"), sessionID: "a")
        switch path {
        case "stop":
            var stopped = streaming("a stopped")
            stopped.finishInterrupted()
            writer.note(stopped, sessionID: "a")
        case "cancel":
            writer.cancel(id: "live", sessionID: "a")
        default:
            writer.flushAll()
        }
        writer.note(streaming("b0"), sessionID: "b")
        writer.note(streaming("b partial"), sessionID: "b")
        #expect(scheduler.scheduledCount == 2)

        scheduler.fire()
        #expect(spy.writes.filter { $0.sessionID == "b" }.map(\.content) == ["b0"])
        scheduler.fire()
        #expect(spy.writes.filter { $0.sessionID == "b" }.map(\.content) == ["b0", "b partial"])
    }

    @Test("A terminal write triggered inside a flush cannot be followed by an obsolete preview")
    func flushDoesNotReplayReplacedRow() {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        var onWrite: ((String) -> Void)?
        let writer = StreamingMessageWriter(
            write: { message, sessionID in
                spy.record(message, sessionID: sessionID)
                let callback = onWrite
                onWrite = nil
                callback?(sessionID)
            },
            clock: { clock.now },
            schedule: { delay, work in scheduler.enqueue(after: delay, clock: clock, work: work) }
        )
        for sessionID in ["a", "b"] {
            writer.note(streaming("start"), sessionID: sessionID)
            writer.note(streaming("partial"), sessionID: sessionID)
        }
        onWrite = { [weak writer] writtenSessionID in
            let otherSessionID = writtenSessionID == "a" ? "b" : "a"
            var stopped = streaming("stopped")
            stopped.finishInterrupted()
            writer?.note(stopped, sessionID: otherSessionID)
        }

        scheduler.fire()

        #expect(spy.writes.map(\.content) == ["start", "start", "partial", "stopped"])
        #expect(spy.interruptions.count == 1)
    }

    @Test("A timer created inside the drain retires when that same drain writes its last row")
    func reentrantTimerCannotDrainUnrelatedBatch() {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        var onWrite: ((String) -> Void)?
        let writer = StreamingMessageWriter(
            write: { message, sessionID in
                spy.record(message, sessionID: sessionID)
                let callback = onWrite
                onWrite = nil
                callback?(sessionID)
            },
            clock: { clock.now },
            schedule: { delay, work in scheduler.enqueue(after: delay, clock: clock, work: work) }
        )
        for sessionID in ["a", "b"] {
            writer.note(streaming("start"), sessionID: sessionID)
            writer.note(streaming("older"), sessionID: sessionID)
        }
        onWrite = { [weak writer] writtenSessionID in
            writer?.note(streaming("newest"), sessionID: writtenSessionID == "a" ? "b" : "a")
        }
        writer.flushAll()
        #expect(spy.writes.map(\.content) == ["start", "start", "older", "newest"])

        writer.note(streaming("c0"), sessionID: "c")
        writer.note(streaming("c1"), sessionID: "c")
        scheduler.fire()
        scheduler.fire()
        #expect(spy.writes.filter { $0.sessionID == "c" }.map(\.content) == ["c0"])
        scheduler.fire()
        #expect(spy.writes.filter { $0.sessionID == "c" }.map(\.content) == ["c0", "c1"])
    }

    @Test("The default scheduler drains only the latest preview on the main actor")
    func defaultSchedulerPreservesTheLatestOwner() async {
        let (spy, clock) = (Spy(), Clock())
        let (results, publish) = AsyncStream.makeStream(of: String.self)
        let writer = StreamingMessageWriter(write: { message, sessionID in
            MainActor.preconditionIsolated()
            spy.record(message, sessionID: sessionID)
            publish.yield("\(sessionID):\(message.content)")
        }, clock: { clock.now })
        writer.note(streaming("first"), sessionID: "owner")
        writer.note(streaming("middle"), sessionID: "owner")
        writer.note(streaming("latest"), sessionID: "owner")
        #expect(spy.writes.map(\.content) == ["first"])
        clock.now += StreamingWritePolicy.interval

        let observed = await withTaskGroup(of: [String]?.self) { group in
            group.addTask {
                var iterator = results.makeAsyncIterator()
                guard let initial = await iterator.next(), let trailing = await iterator.next() else { return nil }
                return [initial, trailing]
            }
            group.addTask {
                do { try await Task.sleep(for: .seconds(3)) }
                catch { return nil }
                return nil
            }
            let value = await group.next() ?? nil
            group.cancelAll()
            return value
        }

        #expect(observed == ["owner:first", "owner:latest"])
        withExtendedLifetime(writer) {}
    }

    @Test("Политика: финал всегда пишется, стриминг — только по интервалу")
    func policyDecisions() {
        let interval = StreamingWritePolicy.interval
        #expect(StreamingWritePolicy.shouldWriteNow(isStreaming: true, isFinished: false,
                                                    now: 10, lastWrite: nil))
        #expect(!StreamingWritePolicy.shouldWriteNow(isStreaming: true, isFinished: false,
                                                     now: 10.1, lastWrite: 10))
        #expect(StreamingWritePolicy.shouldWriteNow(isStreaming: true, isFinished: false,
                                                    now: 10 + interval, lastWrite: 10))
        #expect(StreamingWritePolicy.shouldWriteNow(isStreaming: false, isFinished: true,
                                                    now: 10.01, lastWrite: 10))
        #expect(StreamingWritePolicy.shouldWriteNow(isStreaming: false, isFinished: false,
                                                    now: 10.01, lastWrite: 10))
    }

    @Test("MessageStore: 30 дельт не бьют по БД, финал сохраняет последний текст")
    func messageStoreCoalescesStreamingUpdates() {
        let (spy, clock, scheduler) = (Spy(), Clock(), Scheduler())
        let writer = StreamingMessageWriter(
            write: { spy.record($0, sessionID: $1) },
            clock: { clock.now },
            schedule: { delay, work in scheduler.enqueue(after: delay, clock: clock, work: work) }
        )
        let store = MessageStore(streamingWriter: writer)
        store.currentSessionID = "s1"
        store.append(Message(id: "live", role: .assistant, content: "", isStreaming: true))

        for index in 0..<30 {
            store.update(id: "live") { message in
                message.content += "x\(index);"
            }
        }
        #expect(spy.writes.count == 1)

        store.setFinished(id: "live")
        #expect(spy.writes.last?.content == store.messages[0].content)
        #expect(spy.writes.count == 2)
        scheduler.fire()
        #expect(spy.writes.count == 2)
    }
}
