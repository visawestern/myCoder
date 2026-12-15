import Foundation
import Testing
@testable import MyCoderCore

/// Покрытие ProviderAutoDetector: парсинг ответов, классификация через
/// инъектируемую пробу, эвристика локальности.
@MainActor
@Suite("ProviderAutoDetector — парсинг и детекция")
struct ProviderAutoDetectorTests {

    private struct FakeProbe: ProviderProbe {
        var responses: [String: (Int, Data)] = [:]
        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            responses[url]
        }
    }

    private func body(_ json: String) -> Data { Data(json.utf8) }

    // MARK: - Парсинг

    @Test("parseOllamaTags: извлекает имена")
    func ollamaTags() {
        let data = body(#"{"models":[{"name":"llama3"},{"name":"qwen2"}]}"#)
        #expect(ProviderAutoDetector.parseOllamaTags(data) == ["llama3", "qwen2"])
        #expect(ProviderAutoDetector.parseOllamaTags(body(#"{"models":[]}"#)) == nil)
        #expect(ProviderAutoDetector.parseOllamaTags(body("not json")) == nil)
    }

    @Test("parseOpenAIModels: извлекает id")
    func openAIModels() {
        let data = body(#"{"data":[{"id":"gpt-4o"},{"id":"o3"}]}"#)
        #expect(ProviderAutoDetector.parseOpenAIModels(data) == ["gpt-4o", "o3"])
        #expect(ProviderAutoDetector.parseOpenAIModels(body(#"{"data":[]}"#)) == nil)
    }

    @Test("parseOpenCodeProviders: opencode-приоритет, providerID, объединение")
    func openCodeProviders() {
        let data = body(#"""
        {"providers":[
          {"id":"ollama","models":{"llama3":{}}},
          {"id":"opencode","models":{"opencode-model":{}}}
        ]}
        """#)
        #expect(ProviderAutoDetector.parseOpenCodeProviders(data) == ["opencode-model"])
        #expect(ProviderAutoDetector.parseOpenCodeProviders(data, providerID: "ollama") == ["llama3"])
        #expect(ProviderAutoDetector.parseOpenCodeProviders(data, providerID: "missing") == nil)
        // Объединение всех моделей.
        let data2 = body(#"{"providers":[{"id":"a","models":{"m1":{}}},{"id":"b","models":{"m2":{}}}]}"#)
        #expect(ProviderAutoDetector.parseOpenCodeProviders(data2) == ["m1", "m2"])
        // Пусто/невалидно.
        #expect(ProviderAutoDetector.parseOpenCodeProviders(body(#"{"providers":[]}"#)) == nil)
        #expect(ProviderAutoDetector.parseOpenCodeProviders(body("not json")) == nil)
    }

    // MARK: - isLikelyLocal

    @Test("isLikelyLocal: localhost/локальные подсети/.local")
    func localHeuristics() {
        #expect(ProviderAutoDetector.isLikelyLocal("localhost"))
        #expect(ProviderAutoDetector.isLikelyLocal("127.0.0.1"))
        #expect(ProviderAutoDetector.isLikelyLocal("127.0.0.1"))
        #expect(ProviderAutoDetector.isLikelyLocal("::1"))
        #expect(ProviderAutoDetector.isLikelyLocal("192.168.1.5"))
        #expect(ProviderAutoDetector.isLikelyLocal("10.0.0.1"))
        #expect(ProviderAutoDetector.isLikelyLocal("172.16.0.1"))
        #expect(ProviderAutoDetector.isLikelyLocal("172.31.255.255"))
        #expect(ProviderAutoDetector.isLikelyLocal("myhost.local"))
        #expect(!ProviderAutoDetector.isLikelyLocal("8.8.8.8"))
        #expect(!ProviderAutoDetector.isLikelyLocal("172.32.0.1"))
        #expect(!ProviderAutoDetector.isLikelyLocal("172.15.0.1"))
        #expect(!ProviderAutoDetector.isLikelyLocal("example.com"))
        #expect(!ProviderAutoDetector.isLikelyLocal(""))
    }

    // MARK: - detect

    // Overall budgets below are generous (60s): these tests verify
    // classification of an INSTANT fake probe, not timing. In the full
    // parallel run the cooperative pool starves for tens of seconds, and a
    // 5s budget expired before the probe task was even scheduled — the
    // detector then honestly returned nil and the test failed on load, not
    // on logic. Timing itself is covered by E23E24AutoDetectConfirmationTests.

    @Test("detect: класса Ollama по /api/tags")
    func detectOllama() async {
        var probe = FakeProbe()
        probe.responses["http://127.0.0.1:11434/api/tags"] = (200, body(#"{"models":[{"name":"llama3"}]}"#))
        let info = await ProviderAutoDetector.detect(
            host: "127.0.0.1", port: 11434, probe: probe, overallTimeout: 60)
        #expect(info?.kind == .ollama)
        #expect(info?.models == ["llama3"])
        #expect(info?.baseURL == "http://127.0.0.1:11434")
    }

    @Test("detect: классифицирует OpenCode serve по health+providers")
    func detectOpenCode() async {
        var probe = FakeProbe()
        probe.responses["http://127.0.0.1:4096/global/health"] = (200, body(#"{"ok":true}"#))
        probe.responses["http://127.0.0.1:4096/config/providers"] = (200, body(#"{"providers":[{"id":"opencode","models":{"oc":{}}}]}"#))
        let info = await ProviderAutoDetector.detect(
            host: "127.0.0.1", port: 4096, probe: probe, overallTimeout: 60)
        #expect(info?.kind == .openCode)
        #expect(info?.models == ["oc"])
    }

    @Test("detect: STRATA на порту 8399 по /v1/models")
    func detectStrata() async {
        var probe = FakeProbe()
        probe.responses["http://127.0.0.1:8399/v1/models"] = (200, body(#"{"data":[{"id":"strata-1"}]}"#))
        let info = await ProviderAutoDetector.detect(
            host: "127.0.0.1", port: 8399, probe: probe, overallTimeout: 60)
        #expect(info?.kind == .strata)
        #expect(info?.models == ["strata-1"])
    }

    @Test("detect: ничего не найдено → nil")
    func detectNone() async {
        let probe = FakeProbe(responses: [:])
        let info = await ProviderAutoDetector.detect(
            host: "127.0.0.1", port: 9999, probe: probe, overallTimeout: 2)
        #expect(info == nil)
    }

    // MARK: - Edge/failing branches (coverage 2026-11-24)

    @Test("detect: OpenCode health не 200 → не классифицируется как openCode")
    func detectOpenCodeHealthNot200() async {
        var probe = FakeProbe()
        probe.responses["http://127.0.0.1:4096/global/health"] = (401, body(#"{"error":"locked"}"#))
        probe.responses["http://127.0.0.1:4096/config/providers"] = (200, body(#"{"providers":[{"id":"opencode","models":{"oc":{}}}]}"#))
        let info = await ProviderAutoDetector.detect(
            host: "127.0.0.1", port: 4096, probe: probe, overallTimeout: 60)
        #expect(info == nil)
    }

    @Test("detect: OpenCode providers без models — fallthrough к nil")
    func detectOpenCodeNoModels() async {
        var probe = FakeProbe()
        probe.responses["http://127.0.0.1:4096/global/health"] = (200, body(#"{"ok":true}"#))
        probe.responses["http://127.0.0.1:4096/config/providers"] = (200, body(#"{"providers":[{"id":"opencode","models":{}}]}"#))
        let info = await ProviderAutoDetector.detect(
            host: "127.0.0.1", port: 4096, probe: probe, overallTimeout: 60)
        #expect(info == nil)
    }

    @Test("detect: STRATA проверяется только на дефолтном порту")
    func detectStrataWrongPort() async {
        var probe = FakeProbe()
        probe.responses["http://127.0.0.1:9999/v1/models"] = (200, body(#"{"data":[{"id":"strata-1"}]}"#))
        let info = await ProviderAutoDetector.detect(
            host: "127.0.0.1", port: 9999, probe: probe, overallTimeout: 60)
        #expect(info == nil)
    }

    @Test("detect: истёкший overallTimeout — probes не выполняются")
    func detectExpiredDeadline() async {
        var probe = FakeProbe()
        probe.responses["http://127.0.0.1:11434/api/tags"] = (200, body(#"{"models":[{"name":"llama3"}]}"#))
        let info = await ProviderAutoDetector.detect(
            host: "127.0.0.1", port: 11434, probe: probe, overallTimeout: -1)
        #expect(info == nil)
    }

    @Test("parseOpenCodeProviders: providerID с пустым models — nil")
    func openCodeProvidersEmptyModels() {
        let data = body(#"{"providers":[{"id":"ollama","models":{}}]}"#)
        #expect(ProviderAutoDetector.parseOpenCodeProviders(data, providerID: "ollama") == nil)
    }

    @Test("isLikelyLocal: регистр и пограничные подсети")
    func localHeuristicsEdges() {
        #expect(ProviderAutoDetector.isLikelyLocal("LOCALHOST"))
        #expect(ProviderAutoDetector.isLikelyLocal("172.16.0.1"))
        #expect(ProviderAutoDetector.isLikelyLocal("172.31.255.255"))
        #expect(!ProviderAutoDetector.isLikelyLocal("172.32.0.1"))
        #expect(!ProviderAutoDetector.isLikelyLocal("172.abc.0.1"))
    }
}
