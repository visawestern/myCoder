import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

/// Книга улучшений, п. 5.1: `AppLog.attempt` — видимая замена голому `try?`.
/// Строки ловятся через task-local `failureSink`, файл лога не трогается.
@Suite("AppLog.attempt — ошибка не исчезает молча (книга, п. 5.1)", .timeLimit(.minutes(1)))
struct AppLogAttemptTests {

    private struct Boom: Error, CustomStringConvertible {
        var description: String { "disk is full" }
    }

    @Test("Успех: значение проходит насквозь, лог пуст")
    func successPassesValueThrough() {
        let lines = SendableBox<[String]>([])
        let value = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            AppLog.attempt("Read answer") { () throws -> Int in 42 }
        }
        #expect(value == 42)
        #expect(lines.value.isEmpty)
    }

    @Test("Ошибка: nil, как у try?, но строка с контекстом и причиной в логе")
    func failureIsLoggedWithContext() {
        let lines = SendableBox<[String]>([])
        let value = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            AppLog.attempt("Save chat 42") { () throws -> Int in throw Boom() }
        }
        #expect(value == nil)
        #expect(lines.value == ["⚠️ Save chat 42 failed: disk is full"])
    }

    @Test("Контекст строится только при ошибке")
    func contextIsLazy() {
        let built = SendableBox(0)
        let lines = SendableBox<[String]>([])
        _ = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            AppLog.attempt(String(built.update { count -> Int in count += 1; return count })) { () throws -> Int in 1 }
        }
        #expect(built.value == 0)
        #expect(lines.value.isEmpty)
    }

    @Test("Асинхронный вариант тоже пишет ошибку и возвращает nil")
    func asyncFailureIsLogged() async {
        let lines = SendableBox<[String]>([])
        let value = await AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            await AppLog.attemptAsync("Fetch models") { () async throws -> String in throw Boom() }
        }
        #expect(value == nil)
        #expect(lines.value == ["⚠️ Fetch models failed: disk is full"])
    }

    @Test("Формат строки один для attempt и ручного reportFailure")
    func failureLineFormat() {
        #expect(AppLog.failureLine(context: "Open db", error: Boom()) == "⚠️ Open db failed: disk is full")
    }

    private final class CallerOwnedValue {
        var count = 0
    }

    @MainActor
    @Test("Async attempt keeps the caller's actor and does not transfer its value")
    func asyncAttemptKeepsCallerIsolation() async {
        let owned = CallerOwnedValue()
        let result = await AppLog.attemptAsync("Actor-owned operation") {
            await Task.yield()
            MainActor.assertIsolated()
            owned.count += 1
            return owned
        }
        #expect(result === owned)
        #expect(owned.count == 1)
    }
}
