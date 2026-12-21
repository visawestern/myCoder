import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport

@Suite("Window project management uses only its captured SQLite owner")
struct WindowProjectRegistryTests {
    @Test func restoreRelinkAndRegistryRemovalCannotTouchAnIdenticalProjectInAnotherWindow() throws {
        let (a, b) = makeOwners()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-window-registry-\(UUID())", isDirectory: true)
        let oldPath = root.appendingPathComponent("original").path
        let newPath = root.appendingPathComponent("relocated").path
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let entryA = ProjectRegistryEntry(path: oldPath, name: "Window A", archivedAt: date)
        let entryB = ProjectRegistryEntry(path: oldPath, name: "Window B", archivedAt: date)
        try a.replace([entryA])
        try b.replace([entryB])

        #expect(a.entries().map(\.name) == ["Window A"])
        #expect(b.entries().map(\.name) == ["Window B"])
        try a.restore(id: entryA.id)
        #expect(a.entries().first?.isArchived == false)
        #expect(b.entries().first?.isArchived == true)

        try a.relink(id: entryA.id, toNewPath: newPath)
        let relocatedID = ProjectIdentityLogic.projectID(for: newPath)
        #expect(a.entries().map(\.id) == [relocatedID])
        #expect(b.entries().map(\.id) == [entryB.id])

        // Registry-row cleanup only: this fixture never creates or deletes a project folder.
        try a.replace(ProjectRegistryLogic.remove(id: relocatedID, in: a.entries()))
        #expect(a.entries().isEmpty)
        #expect(b.entries().map(\.name) == ["Window B"])
    }

    @Test func configurationTransferUsesTheChosenOwnersRegistryAndDefaults() throws {
        let (a, b) = makeOwners()
        let aDefaults = TestDefaults("registry-export")
        let bDefaults = TestDefaults("registry-import")
        var settings = AppSettings()
        settings.theme = .light
        settings.save(to: aDefaults)
        settings.theme = .dark
        settings.save(to: bDefaults)
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-window-registry-\(UUID()).json")
        defer {
            do { try FileManager.default.removeItem(at: file) }
            catch { Issue.record("Could not remove the isolated registry export fixture") }
        }
        let path = file.deletingPathExtension().path
        try a.replace([ProjectRegistryEntry(path: path, name: "Exported A")])
        try b.replace([ProjectRegistryEntry(path: path, name: "Prior B")])

        try #require(a.exportConfiguration(defaults: aDefaults, to: file))
        #expect(a.entries().map(\.name) == ["Exported A"])
        #expect(b.entries().map(\.name) == ["Prior B"])
        try #require(b.importConfiguration(from: file, defaults: bDefaults))
        #expect(a.entries().map(\.name) == ["Exported A"])
        #expect(b.entries().map(\.name) == ["Exported A"])
        #expect(AppSettings.load(from: bDefaults).theme == .light)

        try Data("invalid backup".utf8).write(to: file)
        #expect(!b.importConfiguration(from: file, defaults: bDefaults))
        #expect(b.entries().map(\.name) == ["Exported A"])
        #expect(AppSettings.load(from: bDefaults).theme == .light)
    }

    private func makeOwners() -> (WindowProjectRegistry, WindowProjectRegistry) {
        (WindowProjectRegistry(database: DatabaseBridge(db: .createInMemory())),
         WindowProjectRegistry(database: DatabaseBridge(db: .createInMemory())))
    }
}
