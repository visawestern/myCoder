import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// User directive 2026-11-03 (п.1): the internal model is the component that
/// turns the user's words into a plan for context assembly. It must take part
/// by default — an opt-in switch meant it never ran, and every pack silently
/// fell back to the deterministic plan.
@MainActor
@Suite("Внутренняя модель: участие по умолчанию")
struct LocalPlannerSettingsTests {

    /// Fresh isolated suite; its domain is removed when the test releases it.
    ///
    /// - Input: none.
    /// - Output: an empty `TestDefaults` suite.
    /// - What: keeps the planner switch out of the shared domains.
    /// - Dependencies: `TestDefaults`.
    private func freshDefaults() -> UserDefaults {
        TestDefaults("local-planner-settings")
    }

    @Test("Планировщик включён по умолчанию")
    func enabledByDefault() {
        #expect(LocalPlannerSettings.defaultEnabled)
        #expect(LocalPlannerSettings.isEnabled(in: freshDefaults()))
    }

    @Test("Явное выключение пользователем сохраняется")
    func explicitDisableWins() {
        let defaults = freshDefaults()
        defaults.set(false, forKey: LocalPlannerSettings.storageKey)
        #expect(!LocalPlannerSettings.isEnabled(in: defaults))
    }

    // M11 (ревью 2026-12-13): выпадающий список команд в поле ввода
    // забывал выключение при перезапуске.
    @Test("Выключенный список команд в поле ввода переживает перезапуск")
    func inputDropdownPersists() {
        let defaults = freshDefaults()
        let first = AppState(defaults: defaults)
        #expect(first.inputDropdownEnabled)
        first.inputDropdownEnabled = false
        let second = AppState(defaults: defaults)
        #expect(!second.inputDropdownEnabled)
    }

    @Test("Явное включение сохраняется")
    func explicitEnableWins() {
        let defaults = freshDefaults()
        defaults.set(true, forKey: LocalPlannerSettings.storageKey)
        #expect(LocalPlannerSettings.isEnabled(in: defaults))
    }

    @Test("Без назначенной внутренней модели пакет честно называет причину")
    func missingInternalModelIsNamedHonestly() async {
        let result = await InternalContextPlanner.plan(
            message: "переделай хранение кадров",
            context: LocalPlannerContext(entities: [], memoryTags: []),
            complete: { _ in throw InternalModelRunner.NoModelError() }
        )
        guard case .fallback(let reason) = result.status else {
            Issue.record("ожидался fallback, получено \(result.status)")
            return
        }
        #expect(reason.lowercased().contains("внутренняя модель не назначена"))
        #expect(result.plan == nil)
    }

    @Test("Таймаут внутренней модели — видимый fallback, а не пустой план")
    func timeoutIsVisibleFallback() async {
        let result = await InternalContextPlanner.plan(
            message: "вопрос",
            context: LocalPlannerContext(entities: [], memoryTags: []),
            complete: { _ in
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return "{}"
            }
        )
        guard case .fallback = result.status else {
            Issue.record("ожидался fallback по таймауту")
            return
        }
    }

    @Test("Пустой ответ внутренней модели — fallback, а не выдуманный план")
    func emptyPlanIsFallback() async {
        let result = await InternalContextPlanner.plan(
            message: "вопрос",
            context: LocalPlannerContext(entities: [], memoryTags: []),
            complete: { _ in #"{"intent":"other","terms":[],"symbols":[],"files":[],"memoryTags":[]}"# }
        )
        guard case .fallback = result.status else {
            Issue.record("ожидался fallback на пустом плане")
            return
        }
    }
}
