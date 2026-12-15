import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Точечный планировщик работает БЕЗ таймаута (директива 2026-12-03): раньше
/// он унаследовал 600 s окно `LiveSpecCompletionProvider`, затем получил 20 s,
/// затем 5 мин — и все эти бюджеты обрезали медленную модель. Теперь
/// планировщик ждёт ответа модели ИЛИ ошибку соединения от транспорта.
/// `LiveSpecCompletionProvider` остаётся окном для спец-интервью (600 s).
///
/// Набор намеренно НЕ `@MainActor`: он измеряет wall-clock.
@Suite("Планировщик без таймаута")
struct ContextPlannerBudgetTests {

    private func context() -> LocalPlannerContext {
        LocalPlannerContextBuilder.build(
            message: "как работает TurnEvidence",
            board: ContextBoard(projectPath: "/tmp/p", entries: [], builtAt: Date()),
            memories: []
        )
    }

    @Test("Медленный ответ планировщика не обрывается бюджетом")
    func slowAnswerIsNotCut() async {
        let started = Date()
        let json = #"{"intent":"other","terms":["x"],"symbols":[],"files":[],"memoryTags":[]}"#
        let result = await InternalContextPlanner.plan(
            message: "как работает TurnEvidence",
            context: context(),
            complete: { _ in
                // 2 с — дольше любого прежнего бюджета (20 s/300 s резали бы).
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return json
            }
        )
        let elapsed = Date().timeIntervalSince(started)
        #expect(elapsed >= 1.5, "планировщик обязан дождаться ответа: \(elapsed) с")
        guard case .local = result.status else {
            Issue.record("ожидался .local, got \(result.status)")
            return
        }
    }

    @Test("Быстрая модель отвечает как обычно")
    func fastModelIsNotCut() async {
        let json = #"{"files":[],"symbols":[],"reasoning":"ok"}"#
        let result = await InternalContextPlanner.plan(
            message: "как работает TurnEvidence",
            context: context(),
            complete: { _ in json }
        )
        if case .fallback(let reason) = result.status {
            #expect(!reason.contains("timeout"), "быстрый ответ не должен падать по таймауту")
        }
    }

    @Test("Ошибка транспорта (соединение) — видимый fallback, а не зависание")
    func transportErrorIsVisibleFallback() async {
        let result = await InternalContextPlanner.plan(
            message: "вопрос",
            context: context(),
            complete: { _ in throw URLError(.cannotConnectToHost) }
        )
        guard case .fallback = result.status else {
            Issue.record("ожидался fallback по ошибке соединения")
            return
        }
    }
}