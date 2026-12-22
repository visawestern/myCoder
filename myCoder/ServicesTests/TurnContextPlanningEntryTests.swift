import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Запрос штатного планировщика и разрешение имён")
struct TurnContextPlanningEntryTests {
    private actor ModelRequests {
        private(set) var messages: [[DirectChatMessage]] = []
        func append(_ request: [DirectChatMessage]) { messages.append(request) }
    }

    @Test("Планировщик отправляет фактические имена и отбрасывает придуманные",
          arguments: [false, true], [false, true])
    func planUsesRealBoard(unknownOnly: Bool, useAssignedRoute: Bool) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("planner-entry-\(UUID().uuidString)", isDirectory: true)
        let skills = root.appendingPathComponent("skills", isDirectory: true)
        let skill = skills.appendingPathComponent("measured-speed-fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "Fixture catalog marker 580128".write(
            to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let path = "Sources/CarSpeed.swift"
        let body = "func measureCarSpeed() -> Int { 761502 }\n"
        let record = FileIndexRecord(path: path, hash: "car-speed", size: body.utf8.count,
                                     lastModified: 0, language: "swift", searchableText: body)
        let board = ContextBoardBuilder.build(projectPath: root.path, records: [record])
        let request = "Find CarSpeed"
        let capture = ModelRequests()

        let reply: @Sendable ([DirectChatMessage]) async throws -> String = { messages in
            await capture.append(messages)
            if unknownOnly { return #"{"files":["Sources/Invented.swift"]}"# }
            return """
            {"files":["sources/carspeed.swift","Sources/Invented.swift"],
             "symbols":["measurecarspeed","madeUpSymbol"]}
            """
        }
        let result = await TurnContextPlanningService.plan(
            message: request, board: board, memories: [],
            // The board is already built. No graph input means no on-disk index.
            records: [], priorTurns: [], ledger: nil, skillsRoot: skills,
            // Both routes are fixture-only. No global provider settings or network.
            defaultComplete: { messages, timeout in
                #expect(useAssignedRoute, "Запасной маршрут не должен заменить явный")
                #expect(timeout == nil)
                return try await reply(messages)
            },
            complete: useAssignedRoute ? nil : reply
        )
        let calls = await capture.messages
        #expect(calls.count == 1)
        let sent = try #require(calls.first)
        #expect(sent.map(\.role) == ["system", "user"])
        let prompt = try #require(sent.last?.content)
        #expect(prompt.contains(request))
        #expect(prompt.contains(path))
        #expect(prompt.contains("measureCarSpeed"))
        #expect(prompt.contains("Skill measured-speed-fixture: Fixture catalog marker 580128"))
        #expect(!prompt.contains("761502"))
        if unknownOnly {
            #expect(result.plan == nil)
            #expect(result.status == .fallback(reason: "empty internal plan"))
            #expect(result.dropped == ["file:Sources/Invented.swift"])
        } else {
            guard case .local = result.status else {
                Issue.record("Проверенный ответ модели должен дать локальный план")
                return
            }
            #expect(result.plan?.files == [path])
            #expect(result.plan?.symbols == ["measureCarSpeed"])
            #expect(Set(result.dropped) == ["file:Sources/Invented.swift", "symbol:madeUpSymbol"])
        }
    }
}
