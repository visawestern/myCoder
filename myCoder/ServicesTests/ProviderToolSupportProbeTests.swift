import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 2.1: поддержка нативных инструментов проверяется
/// ответом провайдера, а не ручной галочкой.
@Suite("Проверка поддержки нативных инструментов (книга, п. 2.1)")
struct ProviderToolSupportProbeTests {

    @Test("Поддержку доказывает только завершённый нативный list_dir с JSON-аргументами")
    func requiresNativeCall() {
        let valid = #"{"choices":[{"message":{"tool_calls":[{"id":"1","type":"function","function":{"name":"list_dir","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#
        #expect(ProviderToolSupportProbe.classify(status: 200, body: valid) == true)
        for body in ["", "{}", #"{"choices":[{"message":{"content":"list_dir"}}]}"#,
                     valid.replacingOccurrences(of: "list_dir", with: "read_file"),
                     valid.replacingOccurrences(of: "{}", with: "{"),
                     valid.replacingOccurrences(of: #""finish_reason":"tool_calls""#, with: #""finish_reason":"length""#)] {
            #expect(ProviderToolSupportProbe.classify(status: 200, body: body) == nil)
        }
    }

    @Test("400 с упоминанием tools/function — отказ")
    func rejectionMeansUnsupported() {
        #expect(ProviderToolSupportProbe.classify(
            status: 400, body: "{\"error\":\"tools are not supported\"}") == false)
        #expect(ProviderToolSupportProbe.classify(
            status: 400, body: "unknown field: function") == false)
        #expect(ProviderToolSupportProbe.classify(
            status: 422, body: "tool_choice invalid") == false)
    }

    @Test("Прочие ошибки не меняют флаг")
    func ambiguousErrorsAreNil() {
        #expect(ProviderToolSupportProbe.classify(status: 401, body: "unauthorized") == nil)
        #expect(ProviderToolSupportProbe.classify(status: 429, body: "rate limit") == nil)
        #expect(ProviderToolSupportProbe.classify(status: 500, body: "boom") == nil)
        #expect(ProviderToolSupportProbe.classify(status: 400, body: "bad model") == nil)
    }

    @Test("Пустой адрес или модель не шлют запрос")
    func noRequestWithoutTarget() async {
        #expect(await ProviderToolSupportProbe.probe(baseURL: "", apiKey: nil, model: "m") == nil)
        #expect(await ProviderToolSupportProbe.probe(baseURL: "https://x.test/v1", apiKey: nil, model: "") == nil)
    }
}
