import Testing
import Foundation
@testable import myCoder

@Suite("Приложенные файлы в промпте")
struct AttachedFilePromptLogicTests {

    private func makeProject() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-attach-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var lines = [
            "final class UserStore {",
            "    // TOP_MARKER",
            "    func load(id: String) -> Int { 0 }",
            "}"
        ]
        for index in 1...110 {
            lines.append("// filler \(index)")
        }
        lines.append("// BOTTOM_MARKER")
        try lines.joined(separator: "\n").write(
            to: root.appendingPathComponent("UserStore.swift"),
            atomically: true,
            encoding: .utf8
        )
        return root
    }

    private func records(for root: URL) throws -> [FileIndexRecord] {
        let text = try String(contentsOf: root.appendingPathComponent("UserStore.swift"), encoding: .utf8)
        return [FileIndexRecord(path: "UserStore.swift", hash: "h", size: text.utf8.count,
                                lastModified: 1_700_000_000, language: "swift", searchableText: text)]
    }

    private func priorTurns() -> [ChatHistoryBuilder.Turn] {
        [
            ChatHistoryBuilder.Turn(role: "user", content: "предыдущий вопрос", isFinished: true),
            ChatHistoryBuilder.Turn(role: "assistant", content: "предыдущий ответ", isFinished: true)
        ]
    }

    @Test("Файл уходит в промпт целиком даже без проекта и точечного контекста")
    func smallFileIsEmbeddedWithoutPack() throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("aquarium.html")
        let content = (1...120).map { "строка \($0)" }.joined(separator: "\n")
            + "\n<!-- END_OF_AQUARIUM -->"
        try content.write(to: file, atomically: true, encoding: .utf8)

        let preparation = SendContextPreparationLogic.prepare(
            message: "собери standalone",
            records: [],
            projectPath: "",
            isEnabled: false,
            attachedFiles: [FileInfo(name: "aquarium.html", type: .html, path: file.path)]
        )

        #expect(preparation.modelText.contains("приложен целиком"))
        #expect(preparation.modelText.contains("строка 1\n"))
        #expect(preparation.modelText.contains("END_OF_AQUARIUM"))
        #expect(preparation.warning == nil)
    }

    @Test("Полный файл заменяет свой excerpt и виден в аудите")
    func fullFileReplacesExcerptAndAuditSeesIt() throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("UserStore.swift")

        let preparation = SendContextPreparationLogic.prepare(
            message: "как работает UserStore.load",
            records: try records(for: root),
            projectPath: root.path,
            isEnabled: true,
            priorTurns: priorTurns(),
            attachedFiles: [FileInfo(name: "UserStore.swift", type: .swift, path: file.path)]
        )

        #expect(preparation.pack != nil)
        #expect(preparation.pack?.sections.contains { $0.title == "UserStore.swift" } == false)
        #expect(preparation.pack?.citations.isEmpty == true)
        #expect(preparation.modelText.contains("BOTTOM_MARKER"))
        #expect(preparation.pack?.auditText.contains("BOTTOM_MARKER") == true)
    }

    @Test("Файл больше лимита не вкладывается: пометка в промпте и предупреждение")
    func oversizedFileIsNotEmbedded() throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("huge.js")
        let content = "BIG_START\n" + String(repeating: "x", count: 70_000) + "\nBIG_END"
        try content.write(to: file, atomically: true, encoding: .utf8)

        let preparation = SendContextPreparationLogic.prepare(
            message: "используй файл",
            records: [],
            projectPath: "",
            isEnabled: false,
            attachedFiles: [FileInfo(name: "huge.js", type: .javascript, path: file.path)]
        )

        #expect(!preparation.modelText.contains("BIG_START"))
        #expect(preparation.modelText.contains("не включён"))
        #expect(preparation.warning?.contains("64 КБ") == true)
    }

    @Test("Недоступный файл не роняет отправку и честно называется")
    func missingFileIsReported() throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("gone.html").path

        let preparation = SendContextPreparationLogic.prepare(
            message: "посмотри файл",
            records: [],
            projectPath: "",
            isEnabled: false,
            attachedFiles: [FileInfo(name: "gone.html", type: .html, path: missing)]
        )

        #expect(preparation.modelText.contains("gone.html"))
        #expect(preparation.warning?.contains("не прочитан") == true)
    }

    @Test("Асинхронная подготовка передаёт вложение в текст модели")
    func asyncPreparationEmbedsFile() async throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("aquarium.html")
        try "ASYNC_ATTACHMENT_MARKER".write(to: file, atomically: true, encoding: .utf8)

        let preparation = await SendContextPreparationLogic.prepareAsync(
            message: "используй вложение",
            records: [],
            projectPath: "",
            isEnabled: false,
            attachedFiles: [FileInfo(name: "aquarium.html", type: .html, path: file.path)]
        )

        #expect(preparation.modelText.contains("ASYNC_ATTACHMENT_MARKER"))
    }

    @Test("Полное вложение восстанавливается из сохранённой части compiledContext")
    func fullAttachmentReplaysIntoHistory() {
        let audit = "## Системная инструкция\nправила\n\n" + "## Приложенные файлы\n"
            + AttachedFilePromptLogic.historyStart + "\n### aquarium.html\nFULL_HISTORY_MARKER\n"
            + AttachedFilePromptLogic.historyEnd + "\n## Запрос\nсобери standalone"
        let history = AttachedFilePromptLogic.historyContent(
            content: "первичный запрос",
            parts: [.compiledContext(audit)]
        )

        #expect(history.contains("первичный запрос"))
        #expect(history.contains("FULL_HISTORY_MARKER"))
        #expect(history.contains(AttachedFilePromptLogic.historyStart))
        #expect(!history.contains("правила"))
        #expect(!history.contains("собери standalone"))
    }
}
