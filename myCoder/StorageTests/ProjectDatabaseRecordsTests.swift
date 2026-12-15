import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Покрытие `ProjectDatabaseRecords`: файл — чистые DTO персистентного слоя
/// проектной БД (memberwise init'ы = функции покрытия) + `ProjectDatabaseError`
/// с `LocalizedError`. Тест инстанцирует все 5 записей и матчит каждый кейс
/// ошибки с человеческим описанием.
@Suite("ProjectDatabaseRecords — DTO проектной БД и ошибки")
struct ProjectDatabaseRecordsTests {

    @Test("ProjectDatabaseError: все кейсы + errorDescription")
    func errorCases() {
        let all: [ProjectDatabaseError] = [
            .invalidProjectPath,
            .projectDirectoryNotFound("/no/such/dir"),
            .notInitialized
        ]
        #expect(all[0].errorDescription == "Project path must be an absolute path")
        #expect(all[1].errorDescription == "Project directory does not exist on disk: /no/such/dir")
        #expect(all[2].errorDescription == "Project database connection is not initialized")
        // Equatable различает кейсы и payload'ы.
        #expect(all[1] == ProjectDatabaseError.projectDirectoryNotFound("/no/such/dir"))
        #expect(all[1] != ProjectDatabaseError.projectDirectoryNotFound("/other"))
        #expect(all[0] != ProjectDatabaseError.notInitialized)
    }

    @Test("ProjectSessionRecord: все поля, включая parent/subagent")
    func sessionRecord() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let full = ProjectSessionRecord(
            id: "s1", title: "Chat", createdAt: now, updatedAt: now,
            directory: "/tmp/p", branch: "main", agentMode: "build",
            isArchived: false, tokensUsed: 10, costUsd: 1.5,
            sessionGoal: "цель", modelId: "m", providerId: "prov",
            parentSessionId: "parent", subagentStatus: "running")
        #expect(full.subagentStatus == "running")
        #expect(full.sessionGoal == "цель")
        #expect(full.costUsd == 1.5)

        let bare = ProjectSessionRecord(
            id: "s2", title: "Bare", createdAt: now, updatedAt: now,
            directory: "/tmp/q", branch: nil, agentMode: "plan",
            isArchived: true, tokensUsed: 0, costUsd: 0,
            sessionGoal: nil, modelId: nil, providerId: nil)
        #expect(bare.parentSessionId == nil)
        #expect(bare.subagentStatus == nil)
    }

    @Test("ProjectMessageRecord: роль/финиш/reasoning")
    func messageRecord() {
        let now = Date(timeIntervalSince1970: 2_000)
        let full = ProjectMessageRecord(
            id: "m1", sessionId: "s1", role: "assistant", content: "ответ",
            createdAt: now, reasoning: "думаю", isFinished: true)
        #expect(full.isFinished)
        #expect(full.reasoning == "думаю")
        let bare = ProjectMessageRecord(
            id: "m2", sessionId: "s1", role: "user", content: "привет",
            createdAt: now, reasoning: nil, isFinished: false)
        #expect(!bare.isFinished)
        #expect(bare.reasoning == nil)
    }

    @Test("ProjectMessagePartRecord: все колонки части")
    func partRecord() {
        let full = ProjectMessagePartRecord(
            id: "p1", messageId: "m1", type: "tool_call", content: "c",
            toolName: "read", toolArgs: "{}", toolResult: "done",
            toolCallId: "call1", sequenceOrder: 0)
        #expect(full.toolResult == "done")
        #expect(full.sequenceOrder == 0)
        let bare = ProjectMessagePartRecord(
            id: "p2", messageId: "m1", type: "text", content: "t",
            toolName: nil, toolArgs: nil, toolResult: nil, toolCallId: nil,
            sequenceOrder: 1)
        #expect(bare.toolCallId == nil)
    }

    @Test("ProjectRequestHistoryRecord: операция без сессии")
    func requestHistoryRecord() {
        let now = Date(timeIntervalSince1970: 3_000)
        let withSession = ProjectRequestHistoryRecord(
            id: "h1", sessionId: "s1", type: "file_edit",
            payload: #"{"path":"a.swift"}"#, createdAt: now)
        #expect(withSession.sessionId == "s1")
        let global = ProjectRequestHistoryRecord(
            id: "h2", sessionId: nil, type: "command",
            payload: "ls", createdAt: now)
        #expect(global.sessionId == nil)
    }

    @Test("ProjectUndoEntryRecord: снапшот/messageId по умолчанию")
    func undoEntryRecord() {
        let now = Date(timeIntervalSince1970: 4_000)
        let full = ProjectUndoEntryRecord(
            id: "u1", sessionId: "s1", actionType: "write_file",
            targetPath: "/tmp/a.swift", snapshotId: "snap-1",
            createdAt: now, canUndo: true, messageId: "m1")
        #expect(full.snapshotId == "snap-1")
        #expect(full.messageId == "m1")
        // messageId по умолчанию nil (старые записи).
        let legacy = ProjectUndoEntryRecord(
            id: "u2", sessionId: "s1", actionType: "command",
            targetPath: nil, snapshotId: "snap-2",
            createdAt: now, canUndo: false)
        #expect(legacy.messageId == nil)
        #expect(legacy.canUndo == false)
    }
}