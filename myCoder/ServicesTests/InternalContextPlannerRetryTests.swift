import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Точечный план (`InternalContextPlanner`) БЕЗ таймаута (директива
/// 2026-12-03): ждём, пока внутренняя модель ответит, или пока транспорт сам
/// не отдаст ошибку соединения. Ретрай упавшей части остаётся.
@Suite("Точечный план — без таймаута, ретрай вместо пропуска")
struct InternalContextPlannerRetryTests {

    private func context() -> LocalPlannerContext {
        LocalPlannerContextBuilder.build(
            message: "fix TurnEvidence",
            board: ContextBoard(projectPath: "/tmp/p", entries: [], builtAt: Date()),
            memories: []
        )
    }

    @Test("У планировщика нет таймаута (нет бюджета по умолчанию)")
    func plannerHasNoBudget() {
        // Источник не должен содержать таймаут-механику: откажемся от 20s/300s
        // бюджета целиком — ждём ответа или ошибку соединения.
        let source = (try? RepoRoot.sourceText("myCoder/Sources/ServicesLayer/TurnPresentation.swift")) ?? ""
        #expect(!source.contains("withTimeout"))
        #expect(!source.contains("TimeoutError"))
        #expect(!source.contains("did not answer within"))
    }

    @Test("Медленная, но отвечающая модель НЕ обрывается (никакого 5-минутного реза)")
    func slowButAnsweringModelIsNotCut() async {
        let json = #"{"intent":"fix","terms":["x"],"symbols":[],"files":[],"memoryTags":[]}"#
        let result = await InternalContextPlanner.plan(
            message: "fix",
            context: context(),
            complete: { _ in
                try await Task.sleep(nanoseconds: 2_000_000_000) // 2s: больше любого мыслимого реза
                return json
            }
        )
        guard case .local = result.status else {
            Issue.record("медленный ответ не должен обрываться; got \(result.status)")
            return
        }
    }

    @Test("Ошибка части → РЕТРАЙ на ней, а не пропуск")
    func errorIsRetriedNotSkipped() async {
        let attempts = SendableBox(0)
        let signal = RetryNowSignal()
        let json = #"{"intent":"fix","terms":["x"],"symbols":[],"files":[],"memoryTags":[]}"#
        let result = await InternalContextPlanner.plan(
            message: "fix",
            context: context(),
            retries: .init(sleep: { _ in
                Issue.record("после команды немедленного повтора паузы быть не должно")
                throw CancellationError()
            }, retryNow: signal, onStatus: { _ in signal.request() }),
            complete: { _ in
                let n = attempts.update { $0 += 1; return $0 }
                if n < 2 { throw URLError(.timedOut) }
                return json
            }
        )
        #expect(attempts.value == 2, "часть повторена; attempts=\(attempts.value)")
        guard case .local = result.status else {
            Issue.record("после успешного ретрая ожидался .local, got \(result.status)")
            return
        }
    }

    @Test("50 обрывов сети → видимые повторы до получения плана")
    func connectionErrorRecovers() async {
        let attempts = SendableBox(0)
        let notices = SendableBox([Int]())
        let result = await InternalContextPlanner.plan(
            message: "fix",
            context: context(),
            retries: .init(sleep: { _ in }, onStatus: { notice in
                if !notice.isCountdown { notices.update { $0.append(notice.nextAttempt) } }
            }),
            complete: { _ in
                let n = attempts.update { $0 += 1; return $0 }
                if n <= 50 { throw URLError(.cannotConnectToHost) }
                return #"{"intent":"fix","terms":["x"],"symbols":[],"files":[],"memoryTags":[]}"#
            }
        )
        #expect(attempts.value == 51)
        #expect(notices.value == Array(2...51))
        guard case .local = result.status else {
            Issue.record("после восстановления связи нужен план модели")
            return
        }
    }

    @Test("Отмена во время паузы не запускает следующий запрос")
    func cancelBackoff() async {
        let attempts = SendableBox(0)
        let result = await InternalContextPlanner.plan(
            message: "fix",
            context: context(),
            retries: .init(sleep: { _ in throw CancellationError() }),
            complete: { _ in
                attempts.update { $0 += 1 }
                throw URLError(.timedOut)
            }
        )
        #expect(attempts.value == 1)
        #expect(result.plan == nil)
    }

    @Test("NoModelError не ретраится (факт настройки, не транспортный сбой)")
    func noModelNotRetried() async {
        let attempts = SendableBox(0)
        let result = await InternalContextPlanner.plan(
            message: "fix",
            context: context(),
            complete: { _ in
                attempts.update { $0 += 1 }
                throw InternalModelRunner.NoModelError()
            }
        )
        #expect(attempts.value == 1)
        guard case .fallback(let reason) = result.status else {
            Issue.record("ожидался fallback")
            return
        }
        #expect(reason.lowercased().contains("внутренняя модель не назначена"))
    }
}