import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Owner 2026-12-13: «Индексировать новые папки» — при изменении файла
/// встроенный граф кода проекта обновляется сам, пачкой.
@Suite("Автообновление кодграфа")
struct CodeGraphAutoUpdaterTests {

    /// Счётчик вызовов с замком: обновление идёт на своей очереди.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        func add(_ path: String) { lock.lock(); paths.append(path); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return paths }
    }

    @Test("Пачка изменений даёт один проход графа на проект")
    func coalescesBursts() async throws {
        let calls = Calls()
        let updater = CodeGraphAutoUpdater(update: { calls.add($0) })
        for _ in 0..<5 { updater.schedule(projectPath: "/p/a", delay: 0.05) }
        updater.schedule(projectPath: "/p/b", delay: 0.05)
        updater.schedule(projectPath: "", delay: 0.05)
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(calls.all.filter { $0 == "/p/a" }.count == 1)
        #expect(calls.all.filter { $0 == "/p/b" }.count == 1)
        #expect(!calls.all.contains(""))
    }

    @Test("Изменение файла и открытие проекта планируют обновление графа")
    func watcherSchedulesGraph() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState+FileIndex.swift")
        #expect(source.components(separatedBy: "CodeGraphAutoUpdater.shared.schedule").count == 3)
        #expect(source.contains("let autoGraph = settings.indexNewFolders"))
        let state = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState.swift")
        #expect(state.contains("oldValue.indexNewFolders != settings.indexNewFolders"))
    }
}
