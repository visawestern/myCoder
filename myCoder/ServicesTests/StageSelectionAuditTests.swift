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

    @Test("Строка запроса стадии обрезана: гигантский ход не дампится в лог")
    func requestStageCapsLongMessage() {
        let log = ContextAssemblyLogLogic.begin(
            message: String(repeating: "x", count: 5_000), projectRoot: "/tmp/p")
        let entry = log.entries.first
        #expect((entry?.request.count ?? 0) <= 640)
        #expect(entry?.request.contains("символов") == true)
    }

    @Test("Статус-бар и журнал подключают подсказки вместо технических подписей")
    func technicalLabelWiring() throws {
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
    }

    @Test("Папка без Git не читает прежние изменения и ветку")
    func noRepositoryDoesNotReadPreviousDetails() {
        let projected = RightPanelGitPresentation.visible(isInitialized: false) {
            Issue.record("Неинициализированная папка не должна читать снимок другого проекта")
            return RightPanelGitPresentation(
                branch: "previous-branch", branches: ["previous-branch"],
                additions: 12, deletions: 3, files: [changedFile]
            )
        }
        #expect(projected == nil)
    }

    @Test("Репозиторий передаёт в строки панели ветки и счётчики изменений")
    func repositoryRowsKeepSnapshotData() throws {
        let projected = try #require(RightPanelGitPresentation.visible(isInitialized: true) {
            RightPanelGitPresentation(
                branch: "topic", branches: ["main", "topic"], additions: 12, deletions: 3,
                files: [changedFile]
            )
        })
        #expect(projected.branch == "topic")
        #expect(projected.branches == ["main", "topic"])
        #expect(projected.additions == 12)
        #expect(projected.deletions == 3)
        #expect(projected.files == [changedFile])
        #expect(projected.hasChanges)
    }

    @Test("Чистый репозиторий показывает ветку без изменений, а новый пустой файл — изменение")
    func cleanAndChangeOnlyRepositoriesAreDistinct() throws {
        let clean = try #require(RightPanelGitPresentation.visible(isInitialized: true) {
            RightPanelGitPresentation(branch: "main", branches: ["main"], additions: 0, deletions: 0, files: [])
        })
        #expect(clean.branch == "main")
        #expect(clean.files.isEmpty)
        #expect(!clean.hasChanges)

        let untracked = MimoVcsFileDiff(path: "new.swift", status: "untracked", additions: 0, deletions: 0)
        let withFile = try #require(RightPanelGitPresentation.visible(isInitialized: true) {
            RightPanelGitPresentation(branch: "main", branches: ["main"], additions: 0, deletions: 0, files: [untracked])
        })
        #expect(withFile.files == [untracked])
        #expect(withFile.hasChanges)
    }

    private var changedFile: MimoVcsFileDiff {
        MimoVcsFileDiff(path: "fixture.swift", status: "modified", additions: 12, deletions: 3)
    }
}
