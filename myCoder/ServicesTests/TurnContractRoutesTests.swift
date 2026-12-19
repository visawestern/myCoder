import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 2.3: строка контракта в консоли, нативные схемы запроса и
/// исключения берутся из одного набора на каждом маршруте — для обычного
/// хода, маленькой модели и режима plan.
@Suite("Строка контракта и схемы из одного набора на всех маршрутах (2.3)")
struct TurnContractRoutesTests {
    private static let routes: [SendRoute] = [
        .openAICompatible(baseURL: "http://localhost/v1", apiKey: nil, model: "m"),
        .web(configID: "synthetic"), .acp, .mimoServe,
        .openCodeServe(baseURL: "http://localhost:4096", headers: [:], providerID: "p", model: "m"),
        .none
    ]

    @Test("Заголовок, перечень и исключения консоли совпадают со схемами запроса", arguments: [
        "ordinary", "small", "plan"
    ])
    func consoleMatchesRequest(_ scenario: String) throws {
        for route in Self.routes {
            let instruction = TurnDelivery.build(
                route: route, userRules: "", projectRoot: ".", isProject: false,
                agentMode: scenario == "plan" ? .plan : .build,
                profile: scenario == "small" ? .minimal : nil,
                contextLimitTokens: scenario == "small" ? 8_000 : 128_000,
                message: "Исправь код и делегируй проверку независимому ревьюеру", archive: .disabled)
            let contract = instruction.contract
            let label = "\(route) / \(scenario)"
            let lines = contract.consoleLines
            #expect(lines.first == "контракт: \(contract.names.count) инструментов, исключены: \(contract.exclusions.count)",
                    "\(label)")
            #expect(lines.allSatisfy { $0.count <= 400 }, "\(label)")
            let listed = lines.filter { $0.hasPrefix("включены:") }
                .flatMap { $0.dropFirst("включены:".count).split(separator: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
            #expect(listed == contract.names, "\(label)")
            let excluded = lines.filter { $0.hasPrefix("исключены (") }
                .flatMap { line -> [String] in
                    guard let colon = line.firstIndex(of: ":") else { return [] }
                    return line[line.index(after: colon)...].split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                }
            #expect(Set(excluded) == Set(contract.exclusions.keys.map(\.rawValue)), "\(label)")
            // Схемы запроса — ровно включённые имена, без единого исключённого.
            let schemas = try #require(contract.nativeTools(supported: true))
            let names = schemas.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
            #expect(names == contract.names, "\(label)")
            #expect(Set(names).isDisjoint(with: excluded), "\(label)")
            #expect(instruction.decision.tools.map(\.rawValue) == contract.tools.map(\.rawValue), "\(label)")
        }
    }

    @Test("Контракт подагента: заголовок и перечень в пределах 400 знаков")
    func subagentContractLines() {
        let lines = SubagentRunner.contractLines(WebEmulatedTool.allCases)
        #expect(lines.first == "контракт подагента: \(WebEmulatedTool.allCases.count) инструментов")
        #expect(lines.allSatisfy { $0.count <= 400 })
        let listed = lines.dropFirst().flatMap { $0.dropFirst("включены:".count).split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(listed == WebEmulatedTool.allCases.map(\.rawValue))
        #expect(SubagentRunner.contractLines([]) == ["контракт подагента: 0 инструментов"])
    }
}
