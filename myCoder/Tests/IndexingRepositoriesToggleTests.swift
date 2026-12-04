import Foundation
import Testing
@testable import myCoder

/// Переключатель «Index repositories for instant grep» должен реально
/// включать/выключать индексацию (раньше это была мёртвая настройка: она
/// сохранялась, но нигде не читалась).
///
/// Входы: `AppState` в изолированном доме UserDefaults, временный проект.
/// Выходы: при `indexRepositories == false` watcher не запускается, поиск по
/// индексу и список файлов для `@` пустые; при `true` watcher запускается.
@MainActor
@Suite("Indexing — переключатель indexRepositories")
struct IndexingRepositoriesToggleTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "indexing-toggle-\(UUID().uuidString)")!)
    }

    private func tempProject() throws -> Workspace {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-indexing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "let x = 1".write(to: root.appendingPathComponent("main.swift"),
                              atomically: true, encoding: .utf8)
        return Workspace(name: "IndexProbe", path: root.path)
    }

    @Test("indexRepositories == false: watcher не запускается")
    func disabledSkipsWatcher() throws {
        let state = makeState()
        state.settings.indexRepositories = false
        let workspace = try tempProject()
        state.updateProjectFileIndexWatcher(for: workspace)
        #expect(state.projectFileIndexWatcher == nil)
    }

    @Test("indexRepositories == true: watcher запускается")
    func enabledStartsWatcher() throws {
        let state = makeState()
        state.settings.indexRepositories = true
        let workspace = try tempProject()
        state.updateProjectFileIndexWatcher(for: workspace)
        #expect(state.projectFileIndexWatcher != nil)
        state.projectFileIndexWatcher?.stop()
        state.projectFileIndexWatcher = nil
    }

    @Test("indexRepositories == false: поиск по индексу и список файлов для @ пустые")
    func disabledEmptiesSearchAndDropdown() throws {
        let state = makeState()
        state.settings.indexRepositories = false
        let workspace = try tempProject()
        state.selectedWorkspace = workspace
        #expect(state.searchProjectFiles(query: "main").isEmpty)
        #expect(state.inputDropdownContext().fileNames.isEmpty)
    }

    @Test("Заголовок instant-grep не содержит пометки Beta ни на одном языке")
    func noBetaMarker() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/Services/AppLocalization+Translations1.swift")
        guard let line = source.components(separatedBy: "\n")
            .first(where: { $0.contains(#""locIndexRepositoriesForInstantGrep""#) }) else {
            Issue.record("ключ локализации instant-grep не найден")
            return
        }
        for marker in ["Beta", "ベータ", "베타", "بيتا"] {
            #expect(!line.contains(marker), "пометка \(marker) осталась в \(line)")
        }
    }

    @Test("indexRepositories == false: смена настройки останавливает запущенный watcher")
    func toggleStopsRunningWatcher() throws {
        // settings сохраняются в `.standard` — восстанавливаем предыдущее
        // значение, чтобы не загрязнять другие suites в полном прогоне.
        let defaults = UserDefaults.standard
        let key = "com.mycoder.settings"
        let previous = defaults.data(forKey: key)
        defer {
            if let previous { defaults.set(previous, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        let state = makeState()
        state.settings.indexRepositories = true
        let workspace = try tempProject()
        state.selectedWorkspace = workspace
        #expect(state.projectFileIndexWatcher != nil)

        // Выключение через updateSettings (как из UI) обязано остановить watcher.
        state.updateSettings { $0.indexRepositories = false }
        #expect(state.projectFileIndexWatcher == nil)
    }
}
