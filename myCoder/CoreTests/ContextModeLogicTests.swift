import Testing
@testable import MyCoderCore

/// Три режима контекста (директива 2026-12-05): обычный, точечный,
/// оркестратор. Проверяем поведение режима, а не только его название.
@Suite("Context modes — normal / point / orchestrator")
struct ContextModeLogicTests {

    @Test("Обычный режим: без сбора контекста и без внутренней модели")
    func normalMode() {
        #expect(!ContextModeLogic.collectsPointContext(.normal))
        #expect(!ContextModeLogic.usesInternalPlanner(.normal))
        #expect(!ContextModeLogic.runsDevilsAdvocate(.normal))
        #expect(!ContextModeLogic.requiresInternalModel(.normal))
    }

    @Test("Точечный режим сам включает внутреннюю модель и планировщик")
    func pointContextMode() {
        #expect(ContextModeLogic.collectsPointContext(.pointContext))
        #expect(ContextModeLogic.usesInternalPlanner(.pointContext))
        #expect(!ContextModeLogic.runsDevilsAdvocate(.pointContext))
        #expect(ContextModeLogic.requiresInternalModel(.pointContext))
    }

    @Test("Оркестратор: контекст + адвокат дьявола")
    func orchestratorMode() {
        #expect(ContextModeLogic.collectsPointContext(.orchestrator))
        #expect(ContextModeLogic.usesInternalPlanner(.orchestrator))
        #expect(ContextModeLogic.runsDevilsAdvocate(.orchestrator))
        #expect(ContextModeLogic.requiresInternalModel(.orchestrator))
    }

    @Test("Без внутренней модели точечный и оркестратор не работают")
    func missingModelFallsBackToNormal() {
        #expect(ContextModeLogic.effectiveMode(selected: .pointContext, hasInternalModel: false) == .normal)
        #expect(ContextModeLogic.effectiveMode(selected: .orchestrator, hasInternalModel: false) == .normal)
        #expect(ContextModeLogic.effectiveMode(selected: .normal, hasInternalModel: false) == .normal)
    }

    @Test("С назначенной моделью выбранный режим применяется как есть")
    func modelKeepsSelection() {
        #expect(ContextModeLogic.effectiveMode(selected: .pointContext, hasInternalModel: true) == .pointContext)
        #expect(ContextModeLogic.effectiveMode(selected: .orchestrator, hasInternalModel: true) == .orchestrator)
    }

    @Test("Выбрать режим без модели нельзя — сначала назначить модель")
    func selectionIsGated() {
        #expect(!ContextModeLogic.canSelect(.pointContext, hasInternalModel: false))
        #expect(!ContextModeLogic.canSelect(.orchestrator, hasInternalModel: false))
        #expect(ContextModeLogic.canSelect(.normal, hasInternalModel: false))
        #expect(ContextModeLogic.canSelect(.orchestrator, hasInternalModel: true))
    }

    @Test("Миграция: точечный был выключен → обычный")
    func migrationFromDisabledLegacy() {
        #expect(ContextModeLogic.migrated(
            stored: nil, legacyPointContext: false) == .normal)
    }

    @Test("Миграция: точечный был включён → точечный")
    func migrationToPointContext() {
        #expect(ContextModeLogic.migrated(
            stored: nil, legacyPointContext: true) == .pointContext)
    }

    @Test("Сохранённый режим возвращается как выбранный, effective гейтит ход")
    func storedValueWins() {
        #expect(ContextModeLogic.migrated(
            stored: "orchestrator", legacyPointContext: false) == .orchestrator)
        #expect(ContextModeLogic.migrated(
            stored: "orchestrator", legacyPointContext: true) == .orchestrator)
        #expect(ContextModeLogic.effectiveMode(
            selected: .orchestrator, hasInternalModel: false) == .normal)
        #expect(ContextModeLogic.migrated(
            stored: "not-a-mode", legacyPointContext: false) == .normal)
    }

    /// Живой дефект 2026-12-06: выбранная сессия могла быть stale-копией
    /// без contextModeRaw (восстановление при запуске), и режим чата
    /// падал в глобальный normal вместо сохранённого в БД orchestrator.
    @Test("resolved: сырой режим сессии побеждает загруженный и глобальный")
    func resolvedSessionRawWins() {
        #expect(ContextModeLogic.resolved(
            sessionRaw: "orchestrator", loadedRaw: "pointContext",
            stored: "normal", legacyPointContext: false) == .orchestrator)
    }

    @Test("resolved: загруженная копия сессии лучше глобального дефолта")
    func resolvedLoadedRawWinsOverStored() {
        #expect(ContextModeLogic.resolved(
            sessionRaw: nil, loadedRaw: "orchestrator",
            stored: "normal", legacyPointContext: false) == .orchestrator)
    }

    @Test("resolved: без обоих сырых — миграция глобального дефолта")
    func resolvedFallsBackToMigrated() {
        #expect(ContextModeLogic.resolved(
            sessionRaw: nil, loadedRaw: nil,
            stored: "pointContext", legacyPointContext: false) == .pointContext)
        #expect(ContextModeLogic.resolved(
            sessionRaw: "bogus", loadedRaw: nil,
            stored: nil, legacyPointContext: true) == .pointContext)
    }
}
