import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Аудит стадий сборки точечного контекста (owner 2026-12-08): лог стадии
/// обязан честно показывать, что реально попало в пакет, а не «всё плохо»
/// при полных инструкциях проекта или «done» при пустом содержании.
@Suite("Стадии контекста: честный лог выбора")
struct StageSelectionAuditTests {

    @Test("skillsResult видит инструкции проекта, даже когда скиллов нет")
    func skillsResultSeesProjectInstructions() {
        let (text, status) = ContextAssemblyLogLogic.skillsResult(sections: [
            ContextSection(title: "Инструкции проекта (AGENTS.md)", body: "правила проекта"),
        ])
        #expect(status == .done)
        #expect(text.contains("AGENTS.md"))
    }

    @Test("skillsResult: ни скиллов, ни инструкций — по-прежнему warning")
    func skillsResultStillWarnsWhenEmpty() {
        let (text, status) = ContextAssemblyLogLogic.skillsResult(sections: [
            ContextSection(title: "Запрос", body: "q")
        ])
        #expect(status == .warning)
        #expect(text.contains("нет"))
    }

    @Test("Ledger со пустым содержанием закрывается warning, а не done")
    func emptyLedgerIsWarning() {
        // Статус решает ContextAssemblyLogLogic.ledgerResult (F5): пустo
        // на продолжении — warning; на первом ходе — норма (done).
        #expect(ContextAssemblyLogLogic.ledgerResult(summary: "", isFirstTurn: false).1 == .warning)
        #expect(ContextAssemblyLogLogic.ledgerResult(summary: nil, isFirstTurn: false).1 == .warning)
        #expect(ContextAssemblyLogLogic.ledgerResult(summary: "", isFirstTurn: true).1 == .done)
        #expect(ContextAssemblyLogLogic.ledgerResult(summary: "x", isFirstTurn: false).1 == .done)
    }

    @Test("isGitBusy нельзя присвоить напрямую: только счётчик begin/end")
    func gitBusyFlagIsCounterDerived() throws {
        let appStateGit = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState+Git.swift")
        #expect(appStateGit.contains("var isGitBusy: Bool { gitBusyCount > 0 }"))
        for path in ["myCoder/Sources/UILayer/Views/GitPanelView.swift",
                     "myCoder/Sources/UILayer/Views/RightPanelView.swift",
                     "myCoder/Sources/UILayer/App/AppState+Git.swift"] {
            let source = try RepoRoot.sourceText(path)
            #expect(!source.contains("isGitBusy = true"), "\(path): прямое присваивание true мимо счётчика")
            #expect(!source.contains("isGitBusy = false"), "\(path): прямое присваивание false мимо счётчика")
        }
    }

    @Test("Строка запроса стадии обрезана: гигантский ход не дампится в лог")
    func requestStageCapsLongMessage() {
        let log = ContextAssemblyLogLogic.begin(
            message: String(repeating: "x", count: 5_000), projectRoot: "/tmp/p")
        let entry = log.entries.first
        #expect((entry?.request.count ?? 0) <= 640)
        #expect(entry?.request.contains("символов") == true)
    }

    @Test("Видимые технические подписи убраны с главного экрана: суть — в тултипах")
    func technicalLabelsMovedToTooltips() throws {
        // Цель не задана: строка над композером больше не рисуется.
        let goalPanel = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/GoalStatusPanel.swift")
        #expect(!goalPanel.contains("Text(L.t(AppLocalizationKey.locGoalNoneInChat))"))

        // Статус-бар: соединения — точка с тултипом, а не слово.
        let statusBar = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/StatusBarView.swift")
        #expect(!statusBar.contains("Text(appState.selectedProviderConnected"))
        // Соединение/здоровье провайдера теперь рисует ProviderHealthDot
        // (подсказка внутри), а не голая точка в статус-баре.
        #expect(statusBar.contains("ProviderHealthDot("))
        #expect(statusBar.contains("selectedProviderLabel"), "имя провайдера вместо UUID; UUID/endpoint — в тултипе")
        #expect(!statusBar.contains("Text(ProviderConnectionStatusLogic.endpointLabel("))

        // Журнал сборки: сводка — тултип кнопки, не видимый текст.
        let inputViews = try RepoRoot.inputViewsSourceText
        #expect(inputViews.contains(".help(log.summary.isEmpty"))

        // Терминал без команд — пустой секции нет вовсе.
        let terminal = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/TerminalSection.swift")
        #expect(!terminal.contains("locTerminalEmpty"))

        // Git без репозитория: строки изменений/ветки не рендерятся.
        let rightPanel = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/RightPanelView.swift")
        #expect(rightPanel.contains("if isGitInitialized {\n            HStack(spacing: 8) {\n                Image(systemName: RightPanelLayout.changesIcon)"))
    }

    @Test("Сборка майнит память из ленты перед компиляцией")
    func sendPathMinesMemory() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+DirectSendContext.swift")
        #expect(source.contains("mineAndPersist("))
        #expect(source.contains("sourceMessages: combined"))
        // Число добытых чанков уходит в итог шага памяти (текст — ContextActionText).
        #expect(source.contains("mined: minedCount"))
        #expect(ContextActionText.memoryResult(failed: false, failureReason: "", chunks: 1, mined: 1)
            .contains("новых из переписки"))
    }
}
