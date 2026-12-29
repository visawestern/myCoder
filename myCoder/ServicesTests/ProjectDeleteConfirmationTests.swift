import Testing
import Foundation
import MyCoderCore
import MyCoderServices

@Suite("Project deletion scope")
struct ProjectDeleteConfirmationTests {
    @Test(arguments: AppLanguage.allCases)
    func identifiesExactProject(_ language: AppLanguage) {
        let path = "/Users/test/second/MyApp"
        let text = ProjectDeleteConfirmation.deletionDescription(projectPath: path, language: language)
        #expect(text.hasPrefix(path + "\n\n"))
        #expect(text.contains("myCoder"))
        if language == .russian { #expect(text.contains("Сохранённые чаты и все файлы проекта на диске останутся")) }
        if language == .english { #expect(text.contains("Saved chats and all project files on disk will be kept")) }
    }

    @Test("No stale, duplicate or same-name alternate path can satisfy confirmation")
    func exactCurrentTarget() {
        let entry = ProjectRegistryEntry(path: "/fixture/first/MyApp")
        let neighbor = ProjectRegistryEntry(path: "/fixture/second/MyApp")
        var relinked = entry
        relinked.path = neighbor.path
        #expect(ProjectDeleteConfirmation.isCurrentTarget(entry, in: [entry, neighbor]))
        #expect(!ProjectDeleteConfirmation.isCurrentTarget(entry, in: [neighbor]))
        #expect(!ProjectDeleteConfirmation.isCurrentTarget(entry, in: [relinked]))
        #expect(!ProjectDeleteConfirmation.isCurrentTarget(entry, in: [entry, relinked]))
    }
}
