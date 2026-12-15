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
        let json = #"{"intent":"fix","terms":["x"],"symbols":[],"files":[],"memoryTags":[]}"#
        let result = await InternalContextPlanner.plan(
            message: "fix",
            context: context(),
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

    @Test("Ошибка соединения → честный fallback после ретраев")
    func connectionErrorFallsBack() async {
        let attempts = SendableBox(0)
        let result = await InternalContextPlanner.plan(
            message: "fix",
            context: context(),
            complete: { _ in
                attempts.update { $0 += 1 }
                throw URLError(.cannotConnectToHost)
            }
        )
        #expect(attempts.value == InternalContextPlanner.maxAttemptsPerPart)
        guard case .fallback(let reason) = result.status else {
            Issue.record("ошибка соединения → fallback")
            return
        }
        #expect(!reason.isEmpty)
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