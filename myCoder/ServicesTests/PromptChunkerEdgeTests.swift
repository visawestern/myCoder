import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `PromptChunker.chunk` (пустой context, лимит меньше
/// резерва маркера) и `ProjectIconDiscovery.iconURL` (пустой путь). Чистая
/// логика, без диска.
@Suite("Нарезка промпта и иконки проекта — граничные ветви")
struct PromptChunkerEdgeTests {

    @Test("chunk: пустой или пробельный context → пустой массив")
    func emptyContext() throws {
        #expect(try PromptChunker.chunk(context: "   \n ", limitBytes: 1000).isEmpty)
        #expect(try PromptChunker.chunk(context: "", limitBytes: 1000).isEmpty)
    }

    @Test("chunk: лимит меньше резерва маркера → ошибка")
    func tooSmallLimit() {
        #expect(throws: LocalCompilerError.self) {
            try PromptChunker.chunk(context: "some context", limitBytes: 50, model: "test-model")
        }
    }

    @Test("marker: формат маркера")
    func markerFormat() {
        #expect(PromptChunker.marker(index: 2, total: 5).contains("2/5"))
    }

    @Test("iconURL: пустой путь → nil")
    func emptyProjectPath() {
        #expect(ProjectIconDiscovery.iconURL(forProjectAt: "") == nil)
    }
}
