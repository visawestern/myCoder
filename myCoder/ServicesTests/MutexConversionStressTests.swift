import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 4.2: классы, переведённые с `@unchecked Sendable` +
/// `NSLock` на `Mutex`. Каждый тест — 1 000 параллельных операций через
/// `TaskGroup` без реального ожидания: потерянное обновление или двойной
/// захват одноразового слота видны в итоговом состоянии.
@Suite("Mutex вместо NSLock — 1 000 параллельных операций", .timeLimit(.minutes(1)))
struct MutexConversionStressTests {

    private static let operations = 1_000
    private let remote = URL(string: "https://api.example.com/v1/chat/completions")!

    @Test("LockedOutputBuffer: ни один байт не теряется")
    func outputBufferKeepsEveryByte() async {
        let buffer = LockedOutputBuffer()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<Self.operations {
                group.addTask { buffer.append(Data([0x61])) }
            }
        }
        let text = buffer.finish(out: Data(), err: Data())
        #expect(text == String(repeating: "a", count: Self.operations))
    }

    @Test("OutputAccumulator: текст склеен целиком, код отдан ровно один раз")
    func accumulatorReportsCodeExactlyOnce() async {
        let accumulator = OutputAccumulator()
        let chunk = "ABCD-1234 "
        let reported = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<Self.operations {
                group.addTask { accumulator.append(chunk) == nil ? 0 : 1 }
            }
            var total = 0
            for await value in group { total += value }
            return total
        }
        #expect(reported == 1)
        #expect(accumulator.text.count == chunk.count * Self.operations)
    }

    @Test("WebToolPartsBox: все запуски и завершения учтены")
    func toolPartsBoxLosesNothing() async {
        let box = WebToolPartsBox()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<Self.operations {
                group.addTask { box.appendRunning(name: "read", args: "\(index)", partID: "p\(index)") }
            }
        }
        #expect(box.parts.count == Self.operations)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<Self.operations {
                group.addTask { box.completeLast(name: "read", result: "ok") }
            }
        }
        let parts = box.parts
        #expect(parts.count == Self.operations)
        let finished = parts.filter { part in
            if case .toolCall(_, _, let result, _) = part { return result == "ok" }
            return false
        }
        #expect(finished.count == Self.operations, "ни один вызов не остался «выполняющимся»")
        let ids = Set(parts.map(\.id))
        #expect(ids.count == Self.operations, "каждый вызов перенесён ровно один раз")
    }

    @Test("ChatSpoilerStore: каждая запись видна")
    func spoilerStoreKeepsEveryWrite() async {
        let store = ChatSpoilerStore()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<Self.operations {
                group.addTask { store.setExpanded(index.isMultiple(of: 2), spoilerID: "s\(index)") }
            }
        }
        let values = store.values
        #expect(values.count == Self.operations)
        #expect(values["s10"] == true)
        #expect(values["s11"] == false)
    }

    @Test("Одноместные сигналы веб-чата: забрать можно ровно один раз")
    func oneSlotSignalsHandOutExactlyOnce() async {
        let approval = WebChatApprovalSignal()
        let retry = WebChatRetrySignal()
        let completion = WebChatCompletionSignal()
        completion.recordIfCompleted(.final("done"))
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<Self.operations {
                group.addTask {
                    approval.record("a\(index)")
                    retry.record("r\(index)")
                }
            }
        }
        let takes = await withTaskGroup(of: (Int, Int, Int).self) { group in
            for _ in 0..<Self.operations {
                group.addTask {
                    (approval.take() == nil ? 0 : 1,
                     retry.take() == nil ? 0 : 1,
                     completion.take() ? 1 : 0)
                }
            }
            var total = (0, 0, 0)
            for await value in group {
                total = (total.0 + value.0, total.1 + value.1, total.2 + value.2)
            }
            return total
        }
        #expect(takes.0 == 1)
        #expect(takes.1 == 1)
        #expect(takes.2 == 1)
    }

    @Test("ModelProxyRotation: круг ровный, сдвиг курсора не теряется")
    func proxyRotationIsFairUnderContention() async {
        let rotation = ModelProxyRotation(text: "a:1\nb:2\nc:3\nd:4")
        let now = Date()
        let remote = self.remote
        let hosts = await withTaskGroup(of: String.self) { group in
            for _ in 0..<Self.operations {
                group.addTask { rotation.next(for: remote, now: now)?.host ?? "-" }
            }
            var all: [String] = []
            for await host in group { all.append(host) }
            return all
        }
        let counts = Dictionary(grouping: hosts, by: { $0 }).mapValues(\.count)
        #expect(counts == ["a": 250, "b": 250, "c": 250, "d": 250])
    }

    @Test("PlanEvidenceLedger: параллельные записи не теряются")
    func evidenceLedgerKeepsConcurrentRecords() async throws {
        let ledger = PlanEvidenceLedger()
        let item = PlanEvidenceItem(id: "t", title: "browser", status: "in_progress")
        ledger.synchronize(sessionID: "s", items: [item])
        let window = try #require(ledger.windows(sessionID: "s").first)
        let count = PlanEvidenceLedger.maxCallsPerSession - 1
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<count {
                group.addTask {
                    ledger.record(sessionID: "s", window: window, tool: "edit")
                }
            }
            group.addTask {
                ledger.record(sessionID: "s", window: window, tool: "browser_fetch", hasScreenshot: true)
            }
        }
        #expect(ledger.hasEvidence(sessionID: "s", todoID: "t", title: "browser"))
        #expect(ledger.hasEvidence(sessionID: "s", todoID: "t", title: "browser", screenshot: true),
                "единственная запись со скриншотом не потеряна среди параллельных")
        ledger.reset(sessionID: "s")
        #expect(!ledger.hasEvidence(sessionID: "s", todoID: "t", title: "browser", screenshot: true))
    }

    @Test("ProjectDeletionProgress: снимок согласован, завершение не затирается")
    func deletionProgressStaysConsistent() async {
        let progress = ProjectDeletionProgress()
        let cancellation = ProjectDeletionCancellation()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<Self.operations {
                group.addTask {
                    progress.update(completed: index, total: Self.operations)
                    if index == Self.operations / 2 {
                        progress.finish()
                        cancellation.cancel()
                    }
                }
            }
        }
        let snapshot = progress.snapshot
        #expect(snapshot.finished)
        #expect(snapshot.total == Self.operations)
        #expect((0..<Self.operations).contains(snapshot.completed))
        #expect(cancellation.isCancelled)
    }

    @Test("WebToolApprovalBox: из 1 000 ответов принят ровно один")
    func approvalBoxAcceptsOneVerdict() async {
        let box = WebToolApprovalBox()
        box.post(WebToolApprovalRequest(id: "call-1", tool: "bash", message: "rm"))
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<Self.operations {
                group.addTask { box.resolve(id: "call-1", approved: index.isMultiple(of: 2)) }
            }
        }
        let verdict = box.verdict(for: "call-1")
        #expect(verdict != nil)
        #expect(box.current() == nil)
        // Ровно один сигнал семафора: ожидание возвращается сразу, без сна.
        #expect(box.awaitAnswer(timeoutSeconds: 60) == verdict)
    }

    @Test("SheetResponseLatch: из 1 000 resume выигрывает ровно один")
    func sheetLatchResumesOnce() async {
        let latch = SheetResponseLatch<Int>()
        let resumed: Int? = await withCheckedContinuation { continuation in
            latch.install(continuation)
            Task {
                await withTaskGroup(of: Void.self) { group in
                    for index in 0..<Self.operations {
                        group.addTask { _ = latch.resume(index) }
                    }
                }
            }
        }
        #expect(resumed != nil)
        #expect(latch.isFinished)
        #expect(!latch.resume(-1), "после выигрыша новые resume — no-op")
    }

    @Test("GoalCompletionAttemptStore: 1 000 параллельных инкрементов — счёт точный")
    func attemptStoreCountsEveryIncrement() async {
        let store = GoalCompletionAttemptStore()
        let goal = UUID()
        let maxSeen = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<Self.operations {
                group.addTask { store.increment(goal) }
            }
            var best = 0
            for await value in group { best = max(best, value) }
            return best
        }
        #expect(store.peek(goal) == Self.operations)
        #expect(maxSeen == Self.operations, "каждый инкремент вернул свой номер")
        store.reset(goal)
        #expect(store.peek(goal) == 0)
    }

    @Test("OpenCodeServeSessionStore: параллельные записи все видны")
    func serveSessionStoreKeepsEveryMapping() async {
        let store = OpenCodeServeSessionStore()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<Self.operations {
                group.addTask { store.remember(sessionID: "ses\(index)", for: "chat\(index)") }
            }
        }
        let missing = (0..<Self.operations).filter { store.sessionID(for: "chat\($0)") != "ses\($0)" }
        #expect(missing.isEmpty)
        store.forget(chatID: "chat0")
        #expect(store.sessionID(for: "chat0") == nil)
    }

    @Test("ModelCooldownStore: параллельные лимиты все записаны, истёкший свободен для всех и ждёт проверки")
    func cooldownStoreKeepsEveryModel() async {
        let store = ModelCooldownStore()
        let now = Date(timeIntervalSince1970: 1_000)
        let later = now.addingTimeInterval(300)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<Self.operations {
                group.addTask {
                    store.setCooldown("m\(index)", until: later, claimedReset: now.addingTimeInterval(40_000))
                }
            }
        }
        let limited = (0..<Self.operations).filter { store.cooldown(for: "m\($0)", now: now) == later }
        #expect(limited.count == Self.operations)
        #expect(store.claimedReset(for: "m7") == now.addingTimeInterval(40_000))
        let freed = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<Self.operations {
                group.addTask { store.cooldown(for: "m1", now: later) == nil ? 1 : 0 }
            }
            var total = 0
            for await value in group { total += value }
            return total
        }
        #expect(freed == Self.operations, "после срока модель свободна для всех вызовов")
        #expect(store.availability(for: "m1", now: later) == .checkDue(since: later),
                "срок паузы — не подтверждение: до ответа модель ждёт проверки (п. 1.8)")
        store.reset()
        #expect(store.cooldown(for: "m2", now: now) == nil)
    }
}
