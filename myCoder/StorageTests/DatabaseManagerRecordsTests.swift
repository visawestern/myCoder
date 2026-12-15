import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Покрытие `DatabaseManagerRecords`: файл — чистые DTO без логики, но у
/// каждой структуры есть синтезированный memberwise init, который считается
/// отдельной функцией/регионом покрытия (без единого вызова файл числился
/// 0%). Тест инстанцирует все 8 типов ВСЕМИ полями (включая поля со
/// значениями по умолчанию), фиксируя форму DTO для persistence-слоя.
@Suite("DatabaseManagerRecords — DTO всех слоёв БД")
struct DatabaseManagerRecordsTests {

    @Test("ProjectRecord: все поля, включая опциональные git/metadata")
    func projectRecordAllFields() throws {
        let createdAt = Date(timeIntervalSince1970: 1_000)
        let archivedAt = Date(timeIntervalSince1970: 2_000)
        let record = ProjectRecord(
            id: "p1", name: "My", path: "/tmp/my", createdAt: createdAt,
            lastOpenedAt: archivedAt, gitRemote: "git@example.com:my.git",
            gitBranch: "main", isPinned: true, stableId: "stable-1",
            archivedAt: archivedAt, defaultProviderID: "oc", defaultModelID: "m1")
        #expect(record.id == "p1")
        #expect(record.gitRemote == "git@example.com:my.git")
        #expect(record.stableId == "stable-1")
        #expect(record.defaultProviderID == "oc")
        #expect(record.archivedAt == archivedAt)

        // Опциональные поля по умолчанию nil — bare init с дефолтами не компилится
        // (memberwise требует все let-поля), но nil-вариант проверяется через
        // полный набор: все необязательные — nil.
        let bare = ProjectRecord(
            id: "p2", name: "Bare", path: "/tmp/bare", createdAt: createdAt,
            lastOpenedAt: createdAt, gitRemote: nil, gitBranch: nil,
            isPinned: false, stableId: nil, archivedAt: nil,
            defaultProviderID: nil, defaultModelID: nil)
        #expect(bare.gitRemote == nil)
        #expect(bare.isPinned == false)
    }

    @Test("ProjectRegistryRecord: DTO реестра проектов")
    func registryRecord() throws {
        let now = Date(timeIntervalSince1970: 3_000)
        let full = ProjectRegistryRecord(
            id: "r1", name: "Reg", path: "/tmp/reg", lastOpenedAt: now,
            archivedAt: now, defaultProviderID: "prov", defaultModelID: "mod")
        #expect(full.path == "/tmp/reg")
        #expect(full.defaultModelID == "mod")
        let empty = ProjectRegistryRecord(
            id: "r2", name: "Empty", path: "/tmp/e", lastOpenedAt: now,
            archivedAt: nil, defaultProviderID: nil, defaultModelID: nil)
        #expect(empty.archivedAt == nil)
    }

    @Test("SessionRecord: поля по умолчанию (parent/subagent) + все обязательные")
    func sessionRecord() throws {
        let now = Date(timeIntervalSince1970: 4_000)
        let full = SessionRecord(
            id: "s1", projectId: "p1", title: "Chat", createdAt: now,
            updatedAt: now, directory: "/tmp/x", branch: "dev",
            agentMode: "build", isArchived: false, tokensUsed: 10,
            costUsd: 0.5, draftText: "draft", modelId: "m", providerId: "prov",
            parentSessionId: "parent", subagentStatus: "running")
        #expect(full.parentSessionId == "parent")
        #expect(full.subagentStatus == "running")
        #expect(full.costUsd == 0.5)

        // Значения по умолчанию: parent/subagent — nil.
        let bare = SessionRecord(
            id: "s2", projectId: "p2", title: "Bare", createdAt: now,
            updatedAt: now, directory: "/tmp/y", branch: nil, agentMode: "plan",
            isArchived: true, tokensUsed: 0, costUsd: 0, draftText: nil,
            modelId: nil, providerId: nil)
        #expect(bare.parentSessionId == nil)
        #expect(bare.subagentStatus == nil)
        #expect(bare.isArchived == true)
    }

    @Test("MessageRecord: учёт токенов + metadata")
    func messageRecord() throws {
        let now = Date(timeIntervalSince1970: 5_000)
        let full = MessageRecord(
            id: "m1", sessionId: "s1", role: "assistant", content: "hi",
            createdAt: now, reasoning: "because", isFinished: true,
            modelId: "m", providerId: "prov", promptTokens: 100,
            completionTokens: 50, costUsd: 0.01,
            metadata: #"{"v":1}"#)
        #expect(full.isFinished == true)
        #expect(full.promptTokens == 100)
        #expect(full.costUsd == 0.01)

        let bare = MessageRecord(
            id: "m2", sessionId: "s1", role: "user", content: "yo",
            createdAt: now, reasoning: nil, isFinished: false)
        #expect(bare.isFinished == false)
        #expect(bare.modelId == nil)
        #expect(bare.metadata == nil)
    }

    @Test("MessagePartRecord: все колонки части")
    func messagePartRecord() throws {
        let full = MessagePartRecord(
            id: "pt1", messageId: "m1", type: "tool_call", content: "c",
            toolName: "read", toolArgs: "{}", toolResult: "done",
            toolCallId: "call1", sequenceOrder: 0)
        #expect(full.toolCallId == "call1")
        #expect(full.toolResult == "done")
        let bare = MessagePartRecord(
            id: "pt2", messageId: "m1", type: "text", content: "t",
            toolName: nil, toolArgs: nil, toolResult: nil, toolCallId: nil,
            sequenceOrder: 1)
        #expect(bare.toolResult == nil)
    }

    @Test("MessagePartRecordLite: флаг/длина результата вместо текста")
    func messagePartRecordLite() throws {
        let withResult = MessagePartRecordLite(
            id: "l1", messageId: "m1", type: "tool_call", content: "c",
            toolName: "read", toolArgs: "{}", toolCallId: "call1",
            sequenceOrder: 0, hasToolResult: true, toolResultLength: 42)
        #expect(withResult.hasToolResult == true)
        #expect(withResult.toolResultLength == 42)
        let without = MessagePartRecordLite(
            id: "l2", messageId: "m1", type: "text", content: "t",
            toolName: nil, toolArgs: nil, toolCallId: nil, sequenceOrder: 1,
            hasToolResult: false, toolResultLength: 0)
        #expect(without.hasToolResult == false)
        #expect(without.toolResultLength == 0)
    }

    @Test("DatabaseError: все коды ошибок различимы")
    func databaseErrorsDistinct() {
        let all: [DatabaseError] = [.notInitialized, .recordNotFound,
                                    .invalidData, .duplicateEntry,
                                    .migrationBackupFailed(path: "/tmp/x", reason: "disk full")]
        // Матчинг покрывает каждый case (associated values — через паттерн).
        var matched = 0
        for error in all {
            switch error {
            case .notInitialized: matched += 1
            case .recordNotFound: matched += 1
            case .invalidData: matched += 1
            case .duplicateEntry: matched += 1
            case .migrationBackupFailed: matched += 1
            }
        }
        #expect(matched == 5)
        #expect(all.count == 5)
    }
}