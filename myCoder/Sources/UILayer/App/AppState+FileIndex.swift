import Foundation
import SwiftUI
import AppKit

/// Индекс файлов проекта и поиск по нему.
extension AppState {
    /// - Input: `workspace` или nil.
    /// - Output: нет.
    /// - What: пересоздаёт watcher под workspace с новой генерацией; при выключенной индексации не запускает.
    /// - Dependencies: `projectFileIndexWatcher`, `projectFileIndexGeneration`, `settings.indexRepositories`.
    package func updateProjectFileIndexWatcher(for workspace: Workspace?) {
        projectFileIndexGeneration &+= 1
        projectFileIndexWatcher?.stop()
        projectFileIndexWatcher = nil
        // «Index repositories for instant grep» — реальный переключатель:
        // выключенный индекс не строится и не обновляется (FSEvents watcher
        // не запускается). Раньше настройка сохранялась, но нигде не читалась.
        guard settings.indexRepositories else { return }
        guard let workspace, !workspace.path.isEmpty else { return }

        let path = workspace.path
        let generation = projectFileIndexGeneration
        let watcher = ProjectFileIndexWatcher(
            projectPath: path,
            generation: generation
        ) { [weak self] eventPath, eventGeneration, changedPaths in
            DispatchQueue.main.async {
                self?.applyProjectFileIndexEvents(
                    projectPath: eventPath, generation: eventGeneration, changedPaths: changedPaths
                )
            }
        }
        projectFileIndexWatcher = watcher
        watcher.start()

        // Baseline: build the project file index once (and only when it is
        // missing) in the background. Every later change is handled
        // event-by-event by `reindexProjectFileChanges` — no repeated full
        // scans. The scan is bounded (400 MB read, 30k records, 5 MB/file)
        // and skips the generated/media directories in `defaultExcludes`.
        // The serial queue guarantees the baseline lands before any event
        // batch applies on top of it.
        let autoGraph = settings.indexNewFolders
        let codeGraph = environment.codeGraph
        projectIndexUpdateQueue.async {
            _ = PointContextIndexLogic.records(projectPath: path)
            // Граф догоняет изменения, сделанные пока проект был закрыт.
            if autoGraph { codeGraph.schedule(projectPath: path) }
        }
    }

    /// - Input: workspace path and generation captured by the watcher and its changed paths.
    /// - Output: schedules incremental indexing only for the active project and generation.
    /// - What: discards batches from an earlier watcher after selection or settings changes.
    /// - Dependencies: `ProjectFileIndexWatcherLogic.shouldApply`.
    package func applyProjectFileIndexEvents(projectPath: String, generation: UInt64, changedPaths: [String]) {
        guard ProjectFileIndexWatcherLogic.shouldApply(
            eventProjectPath: projectPath,
            activeProjectPath: selectedWorkspace?.path ?? "",
            eventGeneration: generation,
            activeGeneration: projectFileIndexGeneration
        ) else { return }
        reindexProjectFileChanges(paths: changedPaths)
    }

    /// Event-driven incremental re-index: FSEvents reported files/directories
    /// that changed; update only those in the stored index and persist the
    /// result. Runs off the main actor (disk I/O + hashing).
    /// - Input: `paths` — [String]
    /// - Output: нет
    /// - What: Event-driven incremental re-index: FSEvents reported files/directories that changed; update only those in the stored index and persist the result. Runs off the main actor (disk I/O + hashing).
    /// - Dependencies: `StreamDiagnostics.isEnabled`, `StreamDiagnostics.log`, `REINDEX`, `ProjectFileIndexStore.load`, `ProjectFileIndexEventUpdater.apply`
    private func reindexProjectFileChanges(paths: [String]) {
        let path = selectedWorkspace?.path ?? ""
        guard !path.isEmpty, !paths.isEmpty else { return }
        if StreamDiagnostics.isEnabled {
            StreamDiagnostics.log(
                "[REINDEX] start paths=\(paths.joined(separator: ","))",
                channel: .agent
            )
        }
        // «Индексировать новые папки» (owner 2026-12-13): изменённый файл
        // обновляет и встроенный граф кода проекта.
        let autoGraph = settings.indexNewFolders
        let codeGraph = environment.codeGraph
        projectIndexUpdateQueue.async {
            let stored = ProjectFileIndexStore.load(projectPath: path)
            let updated = ProjectFileIndexEventUpdater.apply(
                changedPaths: paths,
                stored: stored,
                projectPath: path
            )
            if updated != stored {
                ProjectFileIndexStore.save(projectPath: path, records: updated)
                let live = Set(updated.map(\.path))
                let deleted = stored.map(\.path).filter { !live.contains($0) }
                PointContextIndexLogic.removeFromGraph(deleted, projectPath: path)
                if autoGraph { codeGraph.schedule(projectPath: path) }
                if StreamDiagnostics.isEnabled {
                    StreamDiagnostics.log(
                        "[REINDEX] saved stored=\(stored.count) updated=\(updated.count)",
                        channel: .agent
                    )
                }
            } else if StreamDiagnostics.isEnabled {
                StreamDiagnostics.log(
                    "[REINDEX] no-change stored=\(stored.count)",
                    channel: .agent
                )
            }
        }
    }

    @MainActor
    /// - Input: `query`.
    /// - Output: записи индекса, подходящие под запрос (пусто без индексации/пути).
    /// - What: читает поддерживаемый индекс вместо синхронного сканирования.
    /// - Dependencies: `selectedWorkspace`, `settings.indexRepositories`, `ProjectFileSearchLogic`.
    package func searchProjectFiles(query: String) -> [FileIndexRecord] {
        let path = selectedWorkspace?.path ?? ""
        // С выключенной индексацией репозиториев instant-grep не работает:
        // честно отдаём пустой результат вместо устаревшего индекса.
        guard settings.indexRepositories, !path.isEmpty else { return [] }
        // Read the maintained index. Scanning here ran synchronously on the
        // main thread on every search-palette redraw (and rewrote the whole
        // index), freezing the UI on large repos.
        return ProjectFileSearchLogic.search(
            query: query,
            records: ProjectFileIndexStore.load(projectPath: path)
        )
    }

    /// - Input: нет.
    /// - Output: контекст для дропдауна: навыки, MCP, заголовки сессий, файлы проекта.
    /// - What: собирает источники подсказок из ресурсов и индекса.
    /// - Dependencies: `AgentResourcesLoader`, `sessions`, `selectedWorkspace`, `InputDropdownDataSource`.
    package func inputDropdownContext() -> InputDropdownDataSource.Context {
        let skills = AgentResourcesLoader.loadSkills().map { $0.name }
        let mcpServers = AgentResourcesLoader.loadMCPServers().map { $0.name }
        let sessionTitles = sessions.map { $0.title }
        let path = selectedWorkspace?.path ?? ""
        // Real project files for `@` from the maintained index. The old
        // main-thread scan blocked the dropdown for seconds on a large repo.
        // С выключенной индексацией репозиториев список пуст — без устаревших
        // записей из先前 сохранённого индекса.
        let fileNames = (path.isEmpty || !settings.indexRepositories)
            ? []
            : ProjectFileIndexStore.load(projectPath: path).map(\.path)
        return InputDropdownDataSource.Context(
            commands: availableSlashCommands(state: commandDisabledState),
            installedSkills: skills,
            fileNames: fileNames,
            sessionTitles: sessionTitles,
            mcpServers: mcpServers
        )
    }
}
