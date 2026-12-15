import Foundation
import Testing
@testable import MyCoderCore

/// Все ветви `ProviderAutoDetector.detect` через determinstic mock probe:
/// Ollama / OpenCode serve / STRATA / ничего не найдено.
/// Явный `overallTimeout: 60` — load-proof харнесс (прогон 2026-12-09:
/// мгновенный mock-probe не успевал дойти до дедлайна 10с в перегруженном
/// процессе; политика таймаута проверяется отдельно в E23E24-тестах,
/// дефолт 10с закреплён там же).
@Suite("ProviderAutoDetector — detect по ветвям")
struct ProviderAutoDetectorFlowTests {

    private struct Probe: ProviderProbe {
        let responses: [String: (Int, Data)]

        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            responses[url]
        }
    }

    @Test("Ollama: /api/tags с моделями → .ollama")
    func detectsOllama() async {
        let tags = Data(#"{"models":[{"name":"llama3"}]}"#.utf8)
        let probe = Probe(responses: ["http://h:1/api/tags": (200, tags)])
        let info = await ProviderAutoDetector.detect(host: "h", port: 1, probe: probe, overallTimeout: 60)
        #expect(info?.kind == .ollama)
        #expect(info?.models == ["llama3"])
    }

    @Test("OpenCode: health 200 + providers → .openCode")
    func detectsOpenCode() async {
        let health = Data(#"{"status":"ok"}"#.utf8)
        let providers = Data(#"{"providers":[{"id":"opencode","models":{"m1":{}}}]}"#.utf8)
        let probe = Probe(responses: [
            "http://h:2/global/health": (200, health),
            "http://h:2/config/providers": (200, providers)
        ])
        let info = await ProviderAutoDetector.detect(host: "h", port: 2, probe: probe, overallTimeout: 60)
        #expect(info?.kind == .openCode)
        #expect(info?.models == ["m1"])
    }

    @Test("STRATA: только на собственном порту → .strata")
    func detectsStrata() async {
        let models = Data(#"{"data":[{"id":"strata-model"}]}"#.utf8)
        let port = LocalProviderKind.strata.defaultPort
        let probe = Probe(responses: ["http://h:\(port)/v1/models": (200, models)])
        let info = await ProviderAutoDetector.detect(host: "h", port: port, probe: probe, overallTimeout: 60)
        #expect(info?.kind == .strata)
        #expect(info?.models == ["strata-model"])

        // На другом порту тот же ответ не классифицируется как STRATA.
        let other = Probe(responses: ["http://h:3/v1/models": (200, models)])
        let none = await ProviderAutoDetector.detect(host: "h", port: 3, probe: other, overallTimeout: 60)
        #expect(none == nil)
    }

    @Test("ничего не найдено → nil; не-200 health не считается OpenCode")
    func detectsNothing() async {
        let empty = Probe(responses: [:])
        #expect(await ProviderAutoDetector.detect(host: "h", port: 4, probe: empty, overallTimeout: 60) == nil)

        let failedHealth = Probe(responses: [
            "http://h:5/global/health": (401, Data("denied".utf8))
        ])
        #expect(await ProviderAutoDetector.detect(host: "h", port: 5, probe: failedHealth, overallTimeout: 60) == nil)
    }
}
