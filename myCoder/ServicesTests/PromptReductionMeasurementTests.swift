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
    private static let routes: [(String, SendRoute)] = [
        ("openai", .openAICompatible(baseURL: "http://localhost/v1", apiKey: nil, model: "m")),
        ("acp", .acp)
    ]
    /// Блоки, без которых промпт маленькой модели неполон: контракт
    /// инструментов, безопасность и режим взаимодействия.
    private static let required: [String: Set<String>] = [
        "openai": ["Tool preamble", "Tool guide", "Safety", "Uncertainty contract", "Interaction mode"],
        "acp": ["Collaboration core", "Native tool contract", "Catalog", "Interaction mode"]
    ]

    /// Один и тот же вход, меняется только окно модели.
    private func prompt(_ route: SendRoute, window: Int, mode: PromptInteractionMode) -> TurnDelivery.Instruction {
        TurnDelivery.build(
            route: route, userRules: Self.rules, projectRoot: "/tmp/project", isProject: true,
            agentMode: .build, contextLimitTokens: window, interactionMode: mode, message: Self.message)
    }

    @Test("Промпт маленькой модели в 3+ раза короче полного в токенах и байтах, правила на месте и согласованы")
    func reductionMeasuredWithOneTokenizer() throws {
        var report: [[String: Any]] = []
        for (name, route) in Self.routes {
            for mode in PromptInteractionMode.allCases {
                let small = prompt(route, window: 8_000, mode: mode)
                let full = prompt(route, window: 128_000, mode: mode)
                let smallTokens = ContextUsageLogic.estimateTokens(small.text)
                let fullTokens = ContextUsageLogic.estimateTokens(full.text)
                let label = "\(name)/\(mode): \(smallTokens) vs \(fullTokens) tokens, "
                    + "\(small.text.utf8.count) vs \(full.text.utf8.count) B"
                // Бюджет по окну действует на маршрутах с текстовым контрактом
                // инструментов; внешний агент (ACP) получает сравнение для
                // отчёта и проверку согласованности, без требования 3×.
                if name == "openai" {
                    #expect(smallTokens * 3 <= fullTokens, "\(label)")
                    #expect(small.text.utf8.count * 3 <= full.text.utf8.count, "\(label)")
                }
                let titles = Set(small.blocks.map(\.title))
                let missing = Self.required[name, default: []].subtracting(titles)
                #expect(missing.isEmpty, "\(label): нет блоков \(missing.sorted())")
                #expect(small.text.contains(Self.rules), "\(label): правила владельца потеряны")
                for text in [small.text, full.text] {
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
                try save(name: "\(name)-\(mode)", small: small.text, full: full.text)
            }
        }
        try saveReport(report)
    }

    /// - Input: имя варианта и оба текста.
    /// - Output: нет; без переменной окружения ничего не пишет.
    /// - What: сохраняет пару промптов для пересчёта внешним токенизатором.
    /// - Dependencies: `MYCODER_PROMPT_MEASURE_DIR`.
    private func save(name: String, small: String, full: String) throws {
        guard let directory = Self.outputDirectory() else { return }
        try small.write(to: directory.appendingPathComponent("\(name)-small.txt"), atomically: true, encoding: .utf8)
        try full.write(to: directory.appendingPathComponent("\(name)-full.txt"), atomically: true, encoding: .utf8)
    }

    /// - Input: строки замера.
    /// - Output: нет; без переменной окружения ничего не пишет.
    /// - What: сохраняет числа замера рядом с промптами.
    /// - Dependencies: `MYCODER_PROMPT_MEASURE_DIR`, JSONSerialization.
    private func saveReport(_ rows: [[String: Any]]) throws {
        guard let directory = Self.outputDirectory() else { return }
        let data = try JSONSerialization.data(withJSONObject: ["message": Self.message, "rows": rows],
                                              options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appendingPathComponent("measure.json"))
    }

    /// - Input: нет.
    /// - Output: папка из `MYCODER_PROMPT_MEASURE_DIR` (создаётся) или nil.
    /// - What: замер по умолчанию ничего не пишет на диск.
    /// - Dependencies: ProcessInfo, FileManager.
    private static func outputDirectory() -> URL? {
        guard let path = ProcessInfo.processInfo.environment["MYCODER_PROMPT_MEASURE_DIR"],
              !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return url
    }
}
