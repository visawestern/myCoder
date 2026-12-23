import Testing
import Foundation
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Неблокирующий sheet-промпт создания проекта (owner 2026-12-08):
/// `runModal` останавливал главный поток — API-вызовы висли, пока открыто
/// окно. Latch гарантирует ровно один resume из трёх источников
/// (клик пользователя / таймаут / отмена хода).
@Suite("Sheet response latch — ровно один resume")
struct ProjectlessSheetLatchTests {

    // Отдельная задача сначала регистрирует continuation, потом сообщает
    // родителю о готовности. Таймер не может доказать этот порядок.
    private func installWaiter(on latch: SheetResponseLatch<String>) async throws -> Task<String?, Never> {
        let (readiness, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let waiter = Task {
            await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
                latch.install(cont)
                signal.yield(())
                signal.finish()
            }
        }
        var events = readiness.makeAsyncIterator()
        guard case .some = await events.next() else {
            // Cancellation must not leave a suspended waiter behind. This
            // also works before install, when late install returns nil.
            latch.resume(nil)
            _ = await waiter.value
            throw CancellationError()
        }
        return waiter
    }

    @Test("первый resume выигрывает, последующие отклоняются")
    func firstResumeWins() async throws {
        let latch = SheetResponseLatch<String>()
        let deliver = try await installWaiter(on: latch)
        #expect(latch.resume("ok") == true)
        #expect(latch.resume("late") == false)
        #expect(latch.resume(nil) == false)
        let value = await deliver.value
        #expect(value == "ok")
    }

    @Test("resume до install: install сразу получает nil, а не висит")
    func resumeBeforeInstallDeliversNil() async {
        let latch = SheetResponseLatch<String>()
        #expect(latch.resume("too-early") == false)
        let value = await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            latch.install(cont)
        }
        #expect(value == nil)
    }

    @Test("resume до install помечает isFinished: sheet не должен презентоваться")
    func resumeBeforeInstallMarksFinished() async {
        let latch = SheetResponseLatch<String>()
        #expect(latch.isFinished == false)
        #expect(latch.resume(nil) == false)
        #expect(latch.isFinished)
        let value = await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            latch.install(cont)
        }
        #expect(value == nil)
    }

    @Test("install без resume: isFinished ложен, ожидание живо")
    func installWithoutResumeStaysPending() async throws {
        let latch = SheetResponseLatch<String>()
        let waiting = try await installWaiter(on: latch)
        #expect(latch.isFinished == false)
        #expect(latch.resume("ok") == true)
        #expect(await waiting.value == "ok")
    }

    @Test("таймаут-путь: resume(nil) после установки завершает ожидание")
    func timeoutResumeDeliversNil() async throws {
        let latch = SheetResponseLatch<String>()
        let waiting = try await installWaiter(on: latch)
        #expect(latch.resume(nil) == true)
        let value = await waiting.value
        #expect(value == nil)
    }
}
