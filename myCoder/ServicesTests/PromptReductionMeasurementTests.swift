import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 1.7: сравнительный замер системного промпта до и после бюджета.
///
/// Вход зафиксирован: один и тот же запрос, проект, правила владельца, каталог
/// инструментов и маршрут. «До» — полный промпт: до бюджета по размеру модели
/// его получала любая модель, и сейчас его получает модель с большим окном.
/// «После» — промпт модели с окном 8k. Оба считаются одной функцией
/// (`ContextUsageLogic.estimateTokens`); при `MYCODER_PROMPT_MEASURE_DIR` оба
/// текста и числа сохраняются, чтобы пересчитать их настоящим BPE-токенизатором
/// (`scripts/measure_prompt_tokens.py`).
@Suite("Замер сокращения системного промпта одним токенизатором (1.7)")
struct PromptReductionMeasurementTests {
    private static let message = "создай HTML аквариум с рыбками и анимацией"
    private static let rules = "Правила проекта: не трогай чужие файлы."
    private static let project = "/mycoder-prompt-fixture/non-git-project"
    private static let routes: [(String, SendRoute)] = [
        ("openai", .openAICompatible(baseURL: "http://localhost/v1", apiKey: nil, model: "m")),
        ("acp", .acp),
        ("mimo", .mimoServe)
    ]
    /// Блоки, без которых промпт маленькой модели неполон: контракт
    /// инструментов, безопасность и режим взаимодействия.
    private static let required: [String: Set<String>] = [
        "openai": ["Tool preamble", "Tool guide", "Safety", "Uncertainty contract", "Interaction mode"],
        "acp": ["Collaboration core", "Native tool contract", "Catalog", "Interaction mode"],
        "mimo": ["Collaboration core", "Native tool contract", "Catalog", "Interaction mode"]
    ]

    /// Один и тот же вход, меняется только окно модели.
    private func prompt(_ route: SendRoute, window: Int, mode: PromptInteractionMode,
                        home: URL) -> TurnDelivery.Instruction {
        TurnDelivery.build(
            route: route, userRules: Self.rules,
            projectRoot: Self.project, isProject: true,
            agentMode: .build, contextLimitTokens: window, interactionMode: mode,
            homeDirectory: home, message: Self.message, isMyCoderProject: false)
    }

    @Test("Промпт маленькой модели в 3+ раза короче полного в токенах и байтах, правила на месте и согласованы")
    func reductionMeasuredWithOneTokenizer() throws {
        // Keep the text stable and never load an existing project's Git context.
        try #require(!FileManager.default.fileExists(atPath: Self.project))
        // Never include the machine's installed skills or MCP server IDs.
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-prompt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer {
            do {
                try FileManager.default.removeItem(at: home)
            } catch {
                Issue.record("Не удалось удалить временную папку замера: \(error)")
            }
        }
        let output = try Self.outputDirectory()
        var report: [[String: Any]] = []
        for (name, route) in Self.routes {
            for mode in PromptInteractionMode.allCases {
                let small = prompt(route, window: 8_000, mode: mode, home: home)
                let full = prompt(route, window: 128_000, mode: mode, home: home)
                let smallTokens = ContextUsageLogic.estimateTokens(small.text)
                let fullTokens = ContextUsageLogic.estimateTokens(full.text)
                let label = "\(name)/\(mode): \(smallTokens) vs \(fullTokens) tokens, "
                    + "\(small.text.utf8.count) vs \(full.text.utf8.count) B"
                // Бюджет по окну действует на маршрутах с текстовым контрактом
                // инструментов. Нативные ACP и MiMo входят в отчёт и
                // проверку согласованности, без требования 3×.
                if name == "openai" {
                    #expect(smallTokens * 3 <= fullTokens, "\(label)")
                    #expect(small.text.utf8.count * 3 <= full.text.utf8.count, "\(label)")
                }
                let titles = Set(small.blocks.map(\.title))
                let missing = Self.required[name, default: []].subtracting(titles)
                #expect(missing.isEmpty, "\(label): нет блоков \(missing.sorted())")
                for text in [small.text, full.text] {
                    #expect(text.contains(Self.rules), "\(label): правила владельца потеряны")
                    #expect(text.components(separatedBy: mode.questionsRule).count == 2,
                            "\(label): должна быть ровно одна строка выбранного режима")
                    #expect(PromptRuleBudgetLogic.contradictions(in: [text]).isEmpty, "\(label)")
                }
                let invalid = small.text.components(separatedBy: "\n").filter {
                    !HarnessDecisionLogic.missingTools(requiredBy: [$0], tools: small.contract.tools).isEmpty
                }
                #expect(invalid.isEmpty, "\(label): ссылки на недоступные инструменты \(invalid)")
                report.append([
                    "route": name, "mode": "\(mode)",
                    "smallTokens": smallTokens, "fullTokens": fullTokens,
                    "smallBytes": small.text.utf8.count, "fullBytes": full.text.utf8.count
                ])
                if let output {
                    try save(in: output, name: "\(name)-\(mode)", small: small.text, full: full.text)
                }
            }
        }
        if let output { try saveReport(report, in: output) }
    }

    /// - Input: имя варианта и оба текста.
    /// - Output: нет; без переменной окружения ничего не пишет.
    /// - What: сохраняет пару промптов для пересчёта внешним токенизатором.
    /// - Dependencies: `MYCODER_PROMPT_MEASURE_DIR`.
    private func save(in directory: URL, name: String, small: String, full: String) throws {
        try small.write(to: directory.appendingPathComponent("\(name)-small.txt"), atomically: true, encoding: .utf8)
        try full.write(to: directory.appendingPathComponent("\(name)-full.txt"), atomically: true, encoding: .utf8)
    }

    /// - Input: строки замера.
    /// - Output: нет; без переменной окружения ничего не пишет.
    /// - What: сохраняет числа замера рядом с промптами.
    /// - Dependencies: `MYCODER_PROMPT_MEASURE_DIR`, JSONSerialization.
    private func saveReport(_ rows: [[String: Any]], in directory: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: ["message": Self.message, "rows": rows],
                                              options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appendingPathComponent("measure.json"))
    }

    /// - Input: нет.
    /// - Output: папка из `MYCODER_PROMPT_MEASURE_DIR` (создаётся) или nil.
    /// - What: замер по умолчанию ничего не пишет на диск.
    /// - Dependencies: ProcessInfo, FileManager.
    private static func outputDirectory() throws -> URL? {
        guard let path = ProcessInfo.processInfo.environment["MYCODER_PROMPT_MEASURE_DIR"],
              !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
