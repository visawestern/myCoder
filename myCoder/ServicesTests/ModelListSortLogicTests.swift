import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Сортировка списка моделей в настройках. Раньше метаданные искались
/// заново на КАЖДОЕ сравнение (≈ n·log n поисков на 472 модели OpenRouter);
/// теперь ключи считаются один раз на модель, а порядок — прежний.
@Suite("Сортировка списка моделей")
struct ModelListSortLogicTests {
    private let keys: [String: ModelListSortLogic.Keys] = [
        "openai/gpt-b": .init(name: "gpt-b", context: 128_000, reasoning: true, tools: true),
        "anthropic/claude-a": .init(name: "claude-a", context: 200_000, reasoning: true, tools: true),
        "meta/llama-c": .init(name: "llama-c", context: 8_000, reasoning: false, tools: false),
        "x/Alpha": .init(name: "Alpha", context: -1, reasoning: false, tools: true)
    ]
    private var ids: [String] { ["openai/gpt-b", "meta/llama-c", "x/Alpha", "anthropic/claude-a"] }

    private func sorted(_ order: ModelSortOrder) -> [String] {
        ModelListSortLogic.sorted(ids, order: order) { keys[$0]! }
    }

    @Test("по имени: без префикса провайдера и без учёта регистра")
    func byName() {
        #expect(sorted(.name) == ["x/Alpha", "anthropic/claude-a", "openai/gpt-b", "meta/llama-c"])
    }

    @Test("по контексту: больший сначала, неизвестный в конце")
    func byContext() {
        #expect(sorted(.context) == ["anthropic/claude-a", "openai/gpt-b", "meta/llama-c", "x/Alpha"])
    }

    @Test("reasoning и tools: подходящие сначала, при равенстве — по id")
    func byCapabilities() {
        #expect(sorted(.reasoning) == ["anthropic/claude-a", "openai/gpt-b", "meta/llama-c", "x/Alpha"])
        #expect(sorted(.tools) == ["anthropic/claude-a", "openai/gpt-b", "x/Alpha", "meta/llama-c"])
    }

    @Test("ключи считаются ровно один раз на модель, а не на каждое сравнение")
    func keysComputedOncePerModel() {
        let many = (0..<472).map { "vendor/model-\(($0 * 7919) % 472)" }
        var calls = 0
        let result = ModelListSortLogic.sorted(many, order: .context) { id in
            calls += 1
            return .init(name: id, context: id.count, reasoning: false, tools: true)
        }
        #expect(calls == many.count)
        #expect(result.count == many.count)
    }

    @Test("пустой список и одна модель")
    func edgeCases() {
        #expect(ModelListSortLogic.sorted([], order: .name) { _ in fatalError("не должно вызываться") }.isEmpty)
        #expect(ModelListSortLogic.sorted(["a"], order: .tools) { _ in .init(name: "a", context: 0, reasoning: false, tools: false) } == ["a"])
    }
}
