import Foundation
import Testing
@testable import myCoder

/// Ветви `DatabaseBridge` с изолированным home per-project БД (DI-шов
/// `projectHomeDirectory`) — без трогания ~/.mycoder. Пустой путь — отказ.
@Suite("DatabaseBridge — изолированный home", .serialized)
struct DatabaseBridgeIsolatedHomeTests {

    private func makeProject(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dbbridge-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("пустой путь — resolveProjectDatabase отказ, draft nil")
    func emptyPathNoop() {
        let bridge = DatabaseBridge.shared
        let old = bridge.projectHomeDirectory
        defer { bridge.projectHomeDirectory = old }
        bridge.projectHomeDirectory = FileManager.default.temporaryDirectory
        #expect(bridge.loadSpecWizardDraft(projectPath: "") == nil)
        #expect(!bridge.clearSpecWizardDraft(projectPath: ""))
    }

    @Test("изолированный projectDB — полный цикл spec draft")
    func isolatedDraftRoundTrip() throws {
        let bridge = DatabaseBridge.shared
        let old = bridge.projectHomeDirectory
        defer {
            bridge.projectHomeDirectory = old
        }
        let home = try TestDatabaseScratch.directory("dbbridge-home")
        defer { TestDatabaseScratch.cleanup(home) }
        let project = try makeProject("draft")
        defer {
            ProjectDatabaseManager.evictProject(projectPath: project.path)
            try? FileManager.default.removeItem(at: project)
        }
        bridge.projectHomeDirectory = home

        var draft = SpecWizardDraft()
        draft.goal = "Isolated goal"
        draft.stack = "SwiftUI"
        #expect(bridge.saveSpecWizardDraft(draft, projectPath: project.path))
        let loaded = bridge.loadSpecWizardDraft(projectPath: project.path)
        #expect(loaded?.goal == "Isolated goal")
        #expect(bridge.clearSpecWizardDraft(projectPath: project.path))
        #expect(bridge.loadSpecWizardDraft(projectPath: project.path) == nil)
    }
}
