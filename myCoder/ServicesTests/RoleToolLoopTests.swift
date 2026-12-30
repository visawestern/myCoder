import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Инструменты ролей роутера (владелец 2026-12-13): планировщик и ревью
/// только читают, сбор контекста читает ещё и веб, пишущие роли идут через
/// обычный цикл чата. Модель и инструменты — подставные, сети нет.
@Suite("Role tool loop — read-only roles, refusals, budget")
struct RoleToolLoopTests {

    /// - Input: текст. - Output: ответ роли с usage 10/2.
    /// - What: подставной ответ модели. - Dependencies: `ModelRoleResult`.
    private func reply(_ text: String) -> ModelRoleResult {
        ModelRoleResult(text: text, usage: ModelRoleUsage(inputTokens: 10, outputTokens: 2))
    }

    private let readCall = "```tool\n{\"name\": \"read_file\", \"args\": {\"path\": \"a.swift\"}}\n```"
    private let writeCall = "```tool\n{\"name\": \"write_file\", \"args\": {\"path\": \"a.swift\", \"content\": \"x\"}}\n```"

    @Test("Who may do what: readers read, writers go through the chat loop")
    func accessTable() {
        #expect(RoleToolAccess.readTools(for: .planning).contains("read_file"))
        #expect(!RoleToolAccess.readTools(for: .planning).contains("write_file"))
        #expect(!RoleToolAccess.readTools(for: .planning).contains("run_command"))
        #expect(RoleToolAccess.readTools(for: .research).contains("web_fetch"))
        #expect(!RoleToolAccess.readTools(for: .review).contains("web_fetch"))
        #expect(RoleToolAccess.readTools(for: .dispatch).isEmpty)
        #expect(RoleToolAccess.writes(.execution) && RoleToolAccess.writes(.correction))
        #expect(!RoleToolAccess.writes(.planning) && !RoleToolAccess.writes(.review))
    }

    @Test("Planner reads a file, then answers with the plan")
    func readThenAnswer() async throws {
        var inputs: [String] = []
        var executed: [String] = []
        let loop = RoleToolLoop(role: .planning, allowedTools: RoleToolAccess.readTools(for: .planning))
        let result = try await loop.run(baseInput: "TASK") { input in
            inputs.append(input)
            return inputs.count == 1 ? reply(readCall) : reply("Plan: 1. edit a.swift")
        } execute: { call in
            executed.append(call.name)
            return "let a = 1"
        }
        #expect(executed == ["read_file"])
        #expect(result.text == "Plan: 1. edit a.swift")
        #expect(result.usage?.inputTokens == 20)
        #expect(inputs[0].contains("TASK") && inputs[0].contains("read_file"))
        #expect(inputs[1].contains("let a = 1"), "the second round sees the tool result")
    }

    @Test("A write from the planner is refused and never executed")
    func writeIsRefused() async throws {
        var executed: [String] = []
        var second = ""
        var round = 0
        let loop = RoleToolLoop(role: .planning, allowedTools: RoleToolAccess.readTools(for: .planning))
        _ = try await loop.run(baseInput: "TASK") { input in
            round += 1
            if round == 2 { second = input }
            return round == 1 ? reply(writeCall) : reply("Plan only")
        } execute: { call in
            executed.append(call.name)
            return "ok"
        }
        #expect(executed.isEmpty)
        #expect(second.contains("denied: write_file"))
    }

    @Test("After the budget the role must answer without tools")
    func budgetEnds() async throws {
        var rounds = 0
        var last = ""
        let loop = RoleToolLoop(role: .review, allowedTools: RoleToolAccess.readTools(for: .review), maxIterations: 2)
        let result = try await loop.run(baseInput: "TASK") { input in
            rounds += 1
            last = input
            return reply(rounds == 3 ? "Review complete" : readCall)
        } execute: { _ in "data" }
        #expect(rounds == 3)
        #expect(last.contains("Tool budget is used up"))
        #expect(result.text == "Review complete")
    }

    @Test("A tool request on the last round cannot become the role's answer")
    func exhaustedBudgetRefusesAnotherTool() async {
        let loop = RoleToolLoop(role: .review, allowedTools: ["read_file"], maxIterations: 1)
        var executions = 0
        await #expect(throws: DirectChatError.self) {
            try await loop.run(baseInput: "TASK") { _ in reply(readCall) } execute: { _ in
                executions += 1
                return "data"
            }
        }
        #expect(executions == 1)
    }

    @Test("Captured reader schemas and actual nested tool callbacks exclude unbound storage and other-role tools")
    func capturedReaderDeniedBeforeBackend() async throws {
        let excluded: Set<String> = ["todo_read", "task_list", "code_search", "read_symbol"]
        let proposed = RoleToolAccess.readTools(for: .research).union(["write_file", "mcp__fixture__read"])
        let planner = RoleToolAccess.capturedReaderTools(for: .planning, proposed: proposed)
        let research = RoleToolAccess.capturedReaderTools(for: .research, proposed: proposed)
        #expect(planner == ["read_file", "list_dir", "grep", "glob", "git_status", "git_diff", "git_log"])
        #expect(research == planner.union(["web_fetch", "web_search"]))
        let loop = RoleToolLoop(role: .planning, allowedTools: planner)
        let wireContract = loop.contract()
        for name in excluded.union(["web_fetch", "web_search", "write_file", "mcp__fixture__read"]) {
            #expect(!wireContract.contains("### \(name)\n"))
        }
        let calls = [("todo_read", "{}"), ("task_list", "{}"),
                     ("code_search", #"{"query":"fixture"}"#), ("read_symbol", #"{"id":"fixture"}"#),
                     ("web_search", #"{"query":"fixture"}"#)]
        let requested = calls.map { $0.0 }
        let response = calls.map { name, arguments in
            "```tool\n{\"name\":\"\(name)\",\"args\":\(arguments)}\n```"
        }.joined(separator: "\n")
        var requests: [String] = [], backendCalls: [String] = []
        let result = try await loop.run(baseInput: "Read only") { input in
            requests.append(input)
            return reply(requests.count == 1 ? response : "Denied tools not used")
        } execute: { call in
            backendCalls.append(call.name)
            return "Unexpected provider or storage backend"
        }
        #expect(result.text == "Denied tools not used")
        #expect(backendCalls.isEmpty)
        #expect(requests.count == 2)
        for name in requested { #expect(requests.last?.contains("denied: \(name)") == true) }
    }

    @Test("Text-only reader cannot make a further provider request or tool call from an emitted unadvertised tool")
    func textOnlyReaderEmittedTool() async {
        let loop = RoleToolLoop(role: .planning, allowedTools: [])
        var requests = 0, tools = 0
        await #expect(throws: DirectChatError.self) {
            _ = try await loop.run(baseInput: "No registered project") { _ in
                requests += 1
                return reply("```tool\n{\"name\":\"code_search\",\"args\":{\"query\":\"x\"}}\n```")
            } execute: { _ in tools += 1; return "Never" }
        }
        #expect(requests == 1 && tools == 0)
    }

    @Test("A role without tools sends one plain request")
    func noToolsOneRequest() async throws {
        var rounds = 0
        let loop = RoleToolLoop(role: .dispatch, allowedTools: [])
        let result = try await loop.run(baseInput: "TASK") { input in
            rounds += 1
            #expect(input == "TASK")
            return reply("{\"branches\":[\"code\"]}")
        } execute: { _ in "unused" }
        #expect(rounds == 1)
        #expect(result.text.contains("branches"))
    }
}
