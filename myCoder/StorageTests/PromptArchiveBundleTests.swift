import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Снапшот архива промптов Claude Code в бандле приложения: файл на месте,
/// цел и прошит контрольной суммой; каждая строка разбирается; повреждение
/// отвергается целиком.
@MainActor
@Suite("Архив промптов — снапшот в бандле")
struct PromptArchiveBundleTests {

    /// Манифест с произвольной контрольной суммой для проверок рассогласования.
    private func manifest(count: Int, sha: String) -> PromptArchiveManifest {
        PromptArchiveManifest(
            source: "https://example.invalid/archive", commit: String(repeating: "a", count: 40),
            license: "MIT", licenseNotice: "Copyright (c) 2025 Example", fetchedAt: "2026-12-04",
            fragmentCount: count, jsonlSHA256: sha, jsonlBytes: 0,
            categories: ["system-prompt": count])
    }

    private let line = #"{"id":"system-prompt-x","file":"system-prompt-x.md","category":"system-prompt","topic":"x","name":"Name","description":"Desc","cc_version":"2.1.1","meta":{"agentType":"reviewer"},"sha256":"ab","body":"Line 1\nLine ${X} 2"}"#

    @Test("Снапшот лежит в бандле, цел и прошит контрольной суммой")
    func bundledSnapshotIsValid() throws {
        // Под `swift test` ресурсный бандл пакета доступен через `Bundle.module`;
        // в собранном .app поиск идёт от главного бандла.
        let previous = AgentResourceCatalog.catalogBundle
        AgentResourceCatalog.catalogBundle = PromptArchiveBundle.moduleBundle
        defer { AgentResourceCatalog.catalogBundle = previous }
        let snapshot = try PromptArchiveBundle.load()
        let manifest = snapshot.manifest
        #expect(manifest.source == "https://github.com/Piebald-AI/claude-code-system-prompts")
        #expect(manifest.commit == "6315dfa0b58cf141b9a8d06fa965b622b274e701")
        #expect(manifest.license == "MIT")
        #expect(manifest.licenseNotice.contains("Piebald"))
        #expect(manifest.fragmentCount == 1406)
        // Снимок прошит намеренно: смена коммита архива — отдельное решение.
        #expect(manifest.jsonlSHA256 == "1e081eae9283ab6d0ebb573233b749ee3d2866a6a5c78ee8a2a3b9c6a6dfea19")
        #expect(manifest.categories["system-prompt"] == 218)
        #expect(manifest.categories["skill"] == 109)
        #expect(manifest.categories.values.reduce(0, +) == manifest.fragmentCount)
        #expect(snapshot.fragments.count == manifest.fragmentCount)
        #expect(Set(snapshot.fragments.map(\.id)).count == snapshot.fragments.count)
        // Каждый файл разобран: имя, описание, версия и текст есть у всех.
        #expect(snapshot.fragments.allSatisfy {
            !$0.name.isEmpty && !$0.description.isEmpty && !$0.ccVersion.isEmpty
                && !$0.body.isEmpty && $0.file == "\($0.id).md"
        })
    }

    @Test("Разбор JSONL читает каждое поле и распознаёт шаблон")
    func parseReadsEveryField() throws {
        let fragments = try PromptArchiveBundle.parse(jsonl: Data((line + "\n").utf8))
        let fragment = try #require(fragments.first)
        #expect(fragments.count == 1)
        #expect(fragment.id == "system-prompt-x")
        #expect(fragment.category == "system-prompt")
        #expect(fragment.topic == "x")
        #expect(fragment.name == "Name")
        #expect(fragment.description == "Desc")
        #expect(fragment.ccVersion == "2.1.1")
        #expect(fragment.meta == ["agentType": "reviewer"])
        #expect(fragment.sha256 == "ab")
        #expect(fragment.body == "Line 1\nLine ${X} 2")
        #expect(fragment.isTemplate)
        #expect(fragment.bytes == fragment.body.utf8.count)
    }

    @Test("Пустой файл — пустой архив, а не ошибка")
    func emptyArchiveParsesToNothing() throws {
        #expect(try PromptArchiveBundle.parse(jsonl: Data()).isEmpty)
        #expect(try PromptArchiveBundle.parse(jsonl: Data("\n".utf8)).isEmpty)
    }

    @Test("Битая строка, пустой идентификатор и повтор идентификатора отвергают снапшот")
    func corruptSnapshotIsRejected() {
        let good = line + "\n"
        #expect(throws: PromptArchiveBundleError.corruptLine(2)) {
            try PromptArchiveBundle.parse(jsonl: Data((good + "not json\n").utf8))
        }
        let nameless = good.replacingOccurrences(of: "\"id\":\"system-prompt-x\"", with: "\"id\":\"\"")
        #expect(throws: PromptArchiveBundleError.emptyIdentifier(1)) {
            try PromptArchiveBundle.parse(jsonl: Data(nameless.utf8))
        }
        #expect(throws: PromptArchiveBundleError.duplicateId("system-prompt-x")) {
            try PromptArchiveBundle.parse(jsonl: Data((good + good).utf8))
        }
    }

    @Test("Расхождение контрольной суммы или счётчика отвергает снапшот")
    func mismatchedSnapshotIsRejected() throws {
        let data = Data((line + "\n").utf8)
        let fragments = try PromptArchiveBundle.parse(jsonl: data)
        let sha = PromptArchiveBundle.sha256Hex(data)
        // Согласованный снапшот проходит.
        try PromptArchiveBundle.validate(
            manifest: manifest(count: 1, sha: sha), data: data, fragments: fragments)
        #expect(throws: PromptArchiveBundleError.countMismatch(expected: 2, found: 1)) {
            try PromptArchiveBundle.validate(
                manifest: manifest(count: 2, sha: sha), data: data, fragments: fragments)
        }
        #expect(throws: PromptArchiveBundleError.snapshotMismatch(expected: String(repeating: "0", count: 64), found: sha)) {
            try PromptArchiveBundle.validate(
                manifest: manifest(count: 1, sha: String(repeating: "0", count: 64)), data: data, fragments: fragments)
        }
    }

    @Test("Бандл без ресурса отдаёт явную ошибку, а не пустой архив")
    func missingResourceIsReported() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Empty-\(UUID().uuidString).bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let empty = try #require(Bundle(url: directory))
        #expect(throws: PromptArchiveBundleError.resourceMissing("claude_code_prompt_archive_manifest.json")) {
            try PromptArchiveBundle.load(bundle: empty)
        }
    }
}
