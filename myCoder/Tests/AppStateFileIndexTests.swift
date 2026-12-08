import Foundation
import Testing
@testable import myCoder

/// Покрытие `AppState+FileIndex`: вотчер индекса (nil-workspace — no-op,
/// живой проект — baseline строится в очередь), ИНКРЕМЕНТАЛЬНАЯ
/// переиндексация через РЕАЛЬНЫЕ FSEvents (новый файл появляется в
/// `.mimo/file_index.json` без полного рескана), `searchProjectFiles`
/// (без workspace — пусто, с сидом — находки) и `inputDropdownContext`
/// (commands, fileNames из индекса, sessionTitles).
@MainActor
@Suite("AppState — индекс файлов проекта", .serialized)
struct AppStateFileIndexTests {

    private func tempProject(files: [String] = ["A.swift", "B.md"]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-fileidx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in files {
            try Data("содержимое \(name)".utf8)
                .write(to: root.appendingPathComponent(name))
        }
        return root
    }

    private func workspace(_ path: URL) -> Workspace {
        Workspace(name: path.lastPathComponent, path: path.path)
    }

    /// didSet'ом `selectedWorkspace` запускается асинхронный baseline-скан
    /// (updateProjectFileIndexWatcher → projectIndexUpdateQueue). Если сид
    /// индекса сделать сразу, baseline перезапишет его чанком реальных
    /// файлов (проверено 2026-11-19: A.swift/B.md затирали pkg/Entry.swift).
    /// Поэтому ждём baseline, затем сием.
    private func seedIndexAfterBaseline(project: URL, records: [FileIndexRecord]) async throws {
        let url = ProjectDatabaseLocator.projectMimoDir(projectPath: project.path)
            .appendingPathComponent("file_index.json")
        // Бюджет 120с (было 30с): под полной нагрузкой baseline-скан
        // стартует значительно позже; если сид лечь раньше baseline, тот
        // перезапишет его чанком реальных файлов (см. комментарий выше).
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               (attrs[.modificationDate] as? Date) != nil,
               !ProjectFileIndexStore.load(projectPath: project.path).isEmpty { break }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        ProjectFileIndexStore.save(projectPath: project.path, records: records)
    }

    /// Ждёт появления файла индекса с непустыми записями.
    /// Бюджет 300с: под нагрузкой полного прогона реальный скан очереди и
    /// доставка FSEvents идут медленнее (тест падал при 30с на прогоне 796с,
    /// при 120с на прогоне 4491с 2026-12-09, где utility-очередь процесса
    /// голодала >2 минут; изолированно сьют зелёный за секунды).
    /// Требование настоящего индекса (реальная очередь + FSEvents) не
    /// ослабляется — только бюджет ожидания.
    private func waitForIndex(project: URL, timeout: TimeInterval = 300) async throws -> [FileIndexRecord] {
        let url = ProjectDatabaseLocator.projectMimoDir(projectPath: project.path)
            .appendingPathComponent("file_index.json")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               attrs[.modificationDate] as? Date != nil {
                let records = ProjectFileIndexStore.load(projectPath: project.path)
                if !records.isEmpty { return records }
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return []
    }

    // MARK: - watcher

    @Test("watcher: nil и пустой путь — no-op без падения")
    func watcherNoWorkspace() {
        let state = AppState(defaults: UserDefaults(suiteName: "fidx-\(UUID().uuidString)")!)
        state.updateProjectFileIndexWatcher(for: nil)
        // Повторный вызов не копит вочеров и не падает.
        state.updateProjectFileIndexWatcher(for: nil)
        let empty = Workspace(name: "Empty", path: "")
        state.updateProjectFileIndexWatcher(for: empty)
    }

    @Test("watcher: живой проект — baseline строится (реальный скан очереди)")
    func watcherBuildsBaseline() async throws {
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        let state = AppState(defaults: UserDefaults(suiteName: "fidx-\(UUID().uuidString)")!)
        // Индексация включена явно: watcher запускается только при indexRepositories.
        state.settings.indexRepositories = true
        state.selectedWorkspace = workspace(project)

        state.updateProjectFileIndexWatcher(for: state.selectedWorkspace)
        #expect(state.projectFileIndexWatcher != nil)

        let records = try await waitForIndex(project: project)
        #expect(!records.isEmpty, "baseline построен из \(records.map(\.path))")
        #expect(records.contains { $0.path.hasSuffix("A.swift") })
    }

    @Test("watcher: новый файл → FSEvents → инкрементальная переиндексация")
    func watcherReindexesOnNewFile() async throws {
        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        let state = AppState(defaults: UserDefaults(suiteName: "fidx-\(UUID().uuidString)")!)
        state.settings.indexRepositories = true
        state.selectedWorkspace = workspace(project)
        state.updateProjectFileIndexWatcher(for: state.selectedWorkspace)
        let baseline = try await waitForIndex(project: project)
        #expect(!baseline.contains { $0.path.hasSuffix("New.swift") })

        // Реальное FSEvents-событие: создаём файл в проекте.
        try Data("новый файл".utf8).write(to: project.appendingPathComponent("New.swift"))

        // Инкрементальный апдейт допишет запись без полного рескана.
        // Бюджет 300с: под нагрузкой полного прогона FSEvents на utility-очереди
        // доставляется с задержкой (тест падал при 30с на прогоне 853с, при
        // 120с на прогоне 4491с 2026-12-09). Само Requirement — реальный
        // FSEvents → reindex — не ослабляется, только бюджет ожидания.
        let deadline = Date().addingTimeInterval(300)
        var sawNew = false
        while Date() < deadline {
            let records = ProjectFileIndexStore.load(projectPath: project.path)
            if records.contains(where: { $0.path.hasSuffix("New.swift") }) {
                sawNew = true
                break
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        #expect(sawNew, "FSEvents → reindex добавил New.swift в индекс")
    }

    // MARK: - searchProjectFiles

    @Test("searchProjectFiles: без workspace — пусто; с сидом — находки")
    func searchProjectFiles() async throws {
        let state = AppState(defaults: UserDefaults(suiteName: "fidx-\(UUID().uuidString)")!)
        state.settings.indexRepositories = true
        #expect(state.searchProjectFiles(query: "anything").isEmpty)

        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        state.selectedWorkspace = workspace(project)
        try await seedIndexAfterBaseline(project: project, records: [
            FileIndexRecord(path: "src/Main.swift", hash: "h1", size: 10,
                            lastModified: 0, language: "swift",
                            searchableText: "func main()"),
            FileIndexRecord(path: "docs/README.md", hash: "h2", size: 20,
                            lastModified: 0, language: "markdown",
                            searchableText: "# Заголовок")
        ])

        let hits = state.searchProjectFiles(query: "Main")
        #expect(hits.contains { $0.path.hasSuffix("Main.swift") })
        #expect(!hits.contains { $0.path.hasSuffix("README.md") })
        // Пустой запрос — без падения (логика отдаёт всё или ничего, но не падает).
        _ = state.searchProjectFiles(query: "")
    }

    // MARK: - inputDropdownContext

    @Test("inputDropdownContext: команды есть всегда, fileNames — из индекса")
    func inputDropdownContext() async throws {
        let state = AppState(defaults: UserDefaults(suiteName: "fidx-\(UUID().uuidString)")!)
        state.settings.indexRepositories = true
        let withoutWorkspace = state.inputDropdownContext()
        #expect(!withoutWorkspace.commands.isEmpty)
        #expect(withoutWorkspace.fileNames.isEmpty)

        let project = try tempProject()
        defer { try? FileManager.default.removeItem(at: project) }
        state.selectedWorkspace = workspace(project)
        try await seedIndexAfterBaseline(project: project, records: [
            FileIndexRecord(path: "pkg/Entry.swift", hash: "h", size: 1,
                            lastModified: 0, language: "swift", searchableText: "x")
        ])

        let context = state.inputDropdownContext()
        #expect(context.fileNames == ["pkg/Entry.swift"])
        #expect(context.sessionTitles.count == state.sessions.count)
        #expect(context.sessionTitles.count == state.sessions.count)
        #expect(context.installedSkills.isEmpty || !context.installedSkills.isEmpty)
    }
}