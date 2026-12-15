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

    @Test("первый resume выигрывает, последующие отклоняются")
    func firstResumeWins() async {
        let latch = SheetResponseLatch<String>()
        let deliver = Task {
            await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
                latch.install(cont)
            }
        }
        // Даём задаче установиться в install.
        try? await Task.sleep(nanoseconds: 50_000_000)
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
    func installWithoutResumeStaysPending() async {
        let latch = SheetResponseLatch<String>()
        let waiting = Task {
            await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
                latch.install(cont)
            }
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(latch.isFinished == false)
        #expect(latch.resume("ok") == true)
        #expect(await waiting.value == "ok")
    }

    @Test("таймаут-путь: resume(nil) после установки завершает ожидание")
    func timeoutResumeDeliversNil() async {
        let latch = SheetResponseLatch<String>()
        let waiting = Task {
            await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
                latch.install(cont)
            }
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(latch.resume(nil) == true)
        let value = await waiting.value
        #expect(value == nil)
    }
}
