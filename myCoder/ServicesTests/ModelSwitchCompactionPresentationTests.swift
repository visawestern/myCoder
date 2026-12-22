import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Tests the values consumed by the real compaction banner without contacting
/// a provider or changing the selected route.
@Suite("Model switch compaction presentation")
struct ModelSwitchCompactionPresentationTests {

    @Test("The candidate menu spans enabled server, direct and local catalogs")
    func catalogCombinesOnlyEligibleModels() {
        let server = [
            MimoProviderResponse(id: "server", name: "Server models",
                                 models: ["same": MimoProviderModel(id: "same")]),
            MimoProviderResponse(id: "disabled-server", name: "Disabled",
                                 models: ["not-offered": MimoProviderModel(id: "not-offered")]),
        ]
        let direct = [
            CustomProvider(id: "direct", name: "Direct models", type: .openAI, baseURL: "",
                           models: ["z-last", "hidden", "same"]),
            CustomProvider(id: "disabled-direct", name: "Disabled", type: .openAI, baseURL: "",
                           isEnabled: false, models: ["not-offered"]),
            CustomProvider(id: "retired-direct", name: "Legacy", type: .ollama, baseURL: "",
                           models: ["not-offered"]),
        ]
        let local = [
            LocalProviderConfig(id: "local", kind: .strata, name: "  Workstation  ", models: ["local-model"]),
            LocalProviderConfig(id: "disabled-local", kind: .strata, isEnabled: false, models: ["not-offered"]),
            LocalProviderConfig(id: "retired-local", kind: .openCode, models: ["not-offered"]),
        ]
        let windows = [
            "server::same": 8_000,
            "direct::same": 40_000,
            "direct::z-last": 32_000,
            "local::local-model": 64_000,
        ]
        var windowLookups: [String] = []
        let candidates = ModelSwitchCompactionLogic.catalogCandidates(
            serverProviders: server, customProviders: direct, localProviders: { local },
            isProviderEnabled: { $0 == "server" },
            isModelEnabled: { provider, model in provider != "direct" || model != "hidden" },
            contextWindow: { provider, model in
                let key = "\(provider)::\(model)"
                windowLookups.append(key)
                return windows[key] ?? 0
            }
        )
        #expect(candidates.map(\.key) == ["server::same", "direct::same", "direct::z-last", "local::local-model"])
        #expect(candidates.map(\.providerName) == ["Server models", "Direct models", "Direct models", "Workstation"])
        #expect(candidates.map(\.window) == [8_000, 40_000, 32_000, 64_000])
        #expect(windowLookups == candidates.map(\.key))
        let alternatives = ModelSwitchCompactionLogic.modelsThatFit(usedTokens: 30_000, candidates: candidates)
        #expect(alternatives.map(\.key) == ["local::local-model", "direct::same", "direct::z-last"])
    }

    @Test("The banner keeps the existing action order and disabled-action rules")
    func controlsFollowTheNotice() throws {
        let larger = ModelSwitchCompactionLogic.Candidate(id: "large", window: 64_000,
                                                        providerID: "other", providerName: "Other")
        var notice = try #require(ModelSwitchCompactionLogic.notice(
            previousModel: "old", newModel: "small", usedTokens: 24_000, limitTokens: 8_000,
            candidates: [larger], sessionID: "fixture"))
        #expect(notice.controls == [.stop, .chooseModel])
        #expect(notice.alternatives == [larger])
        notice.phase = .running
        #expect(notice.controls == [.stop, .chooseModel])
        notice.phase = .compacted
        #expect(notice.controls == [.chooseModel])
        notice.summaryMessageID = "summary"
        #expect(notice.controls == [.rollback, .chooseModel])

        notice.alternatives = []
        #expect(notice.controls == [.rollback, .noAlternative])
        for phase: ModelSwitchCompactionNotice.Phase in [.cancelled, .failed, .rolledBack] {
            notice.phase = phase
            #expect(notice.controls == [.retry, .noAlternative])
        }
        notice.retryable = false
        #expect(notice.controls == [.noAlternative])
    }
}
