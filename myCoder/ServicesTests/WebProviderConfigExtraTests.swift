import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие остатков `WebProviderConfig`: усилия модели, множество моделей
/// (обнаруженные + ручные, дедупликация, сортировка, фильтр выбираемости),
/// декодирование модели со значениями по умолчанию и вендорные справочники.
///
/// Входы: реальные JSON-тела и конфиги в памяти (без сети).
/// Выходы: проверенные множества, усилия и декодированные значения.
@Suite("WebProviderConfig — усилия, модели, декодирование")
struct WebProviderConfigExtraTests {

    private func makeConfig(
        discovered: [WebProviderModel] = [],
        manual: [String] = [],
        selectedModel: String = ""
    ) -> WebProviderConfig {
        var config = WebProviderConfig(id: "w1", vendor: .kimi)
        config.discoveredModels = discovered
        config.manuallyAddedModels = manual
        config.selectedModel = selectedModel
        return config
    }

    // MARK: - efforts / allModels

    @Test("efforts(for:): усилия найденной и отсутствующей модели")
    func effortsForModel() {
        let model = WebProviderModel(name: "K2", availableEfforts: [.low, .high])
        let config = makeConfig(discovered: [model])
        #expect(config.efforts(for: "K2") == [.low, .high])
        #expect(config.efforts(for: "nope").isEmpty)
        #expect(config.efforts(for: "").isEmpty)
    }

    @Test("allModels: обнаруженные выбираемые + ручные, дедуп и сортировка")
    func allModels() {
        let selected = WebProviderModel(name: "k2")
        let hidden = WebProviderModel(name: "hidden", isSelectable: false)
        let config = makeConfig(discovered: [selected, hidden],
                                manual: ["zzz", "k2"])
        let all = config.allModels
        #expect(all.contains("k2"))
        #expect(all.contains("zzz"))
        #expect(!all.contains("hidden"))
        #expect(all == all.sorted())
        #expect(all.count == Set(all).count)
    }

    @Test("allModels: без моделей — пусто")
    func allModelsEmpty() {
        #expect(makeConfig().allModels.isEmpty)
    }

    // MARK: - WebProviderModel decoding

    @Test("WebProviderModel: декодирование с полным набором полей")
    func modelDecodingFull() throws {
        let json = """
        {"name":"K2","description":"Fast","availableModes":["think"],
        "availableEfforts":["medium","high"],
        "supportsImageGeneration":true,"supportsDeepResearch":true,
        "supportsWebDev":true,"discoveryStatus":"active",
        "isLiveDiscovered":true,"isSelectable":false,
        "discoveryMessage":"found in menu"}
        """
        let model = try JSONDecoder().decode(WebProviderModel.self, from: Data(json.utf8))
        #expect(model.name == "K2")
        #expect(model.description == "Fast")
        #expect(model.availableModes == ["think"])
        #expect(model.availableEfforts == [.medium, .high])
        #expect(model.supportsImageGeneration)
        #expect(model.supportsDeepResearch)
        #expect(model.supportsWebDev)
        #expect(model.discoveryStatus == .active)
        #expect(model.isLiveDiscovered)
        #expect(!model.isSelectable)
        #expect(model.discoveryMessage == "found in menu")
    }

    @Test("WebProviderModel: устаревший черновик получает значения по умолчанию")
    func modelDecodingDefaults() throws {
        let json = #"{"name":"legacy"}"#
        let model = try JSONDecoder().decode(WebProviderModel.self, from: Data(json.utf8))
        #expect(model.name == "legacy")
        #expect(model.availableModes.isEmpty)
        #expect(model.availableEfforts.isEmpty)
        #expect(model.discoveryStatus == .notDetected)
        #expect(model.isLiveDiscovered == false)
        // isSelectable по умолчанию true — модель не блокируется молча.
        #expect(model.isSelectable)
        #expect(model.parameterProfile.values.isCustomized == false)
        #expect(model.id == "legacy")
    }

    @Test("WebProviderModel: неизвестный уровень усилия — отказ декодирования")
    func modelDecodingBadEffort() throws {
        let json = #"{"name":"bad","availableEfforts":["extreme"]}"#
        #expect(throws: (any Error).self) {
            _ = try JSONDecoder().decode(WebProviderModel.self, from: Data(json.utf8))
        }
    }

    // MARK: - vendor/transport/effort reference

    @Test("WebChatVendor: справочники и каталог")
    func vendorReference() throws {
        for vendor in WebChatVendor.allCases {
            #expect(!vendor.displayName.isEmpty)
            #expect(!vendor.defaultChatURL.isEmpty || vendor == .custom)
            // Если каталог знает вендора — модели берутся из него.
            let catalog = try WebProviderCatalog.loadBundled()
            if let entry = catalog.selectors(for: vendor.id) {
                #expect(vendor.defaultModels == entry.models)
            } else {
                #expect(vendor.defaultModels.isEmpty)
            }
        }
    }

    @Test("WebEffort/WebTransport: идентификаторы и round-trip")
    func effortTransportReference() throws {
        #expect(WebEffort.allCases.map(\.id) == ["low", "medium", "high"])
        for effort in WebEffort.allCases {
            #expect(WebEffort(rawValue: effort.rawValue) == effort)
            #expect(!effort.displayName.isEmpty)
        }
        #expect(WebTransport.allCases.map(\.id) == ["playwrightMCP", "cdpCookies"])
        #expect(WebTransport(rawValue: "cdpCookies") == .cdpCookies)
        #expect(WebTransport(rawValue: "nope") == nil)

        let decoded = try JSONDecoder().decode([WebEffort].self,
                                               from: Data(#"["low","high"]"#.utf8))
        #expect(decoded == [.low, .high])
    }

    @Test("WebDiscoveryStatus: все категории")
    func discoveryStatus() {
        for status in [WebDiscoveryStatus.active, .inactive, .unsupported, .notDetected] {
            #expect(WebDiscoveryStatus(rawValue: status.rawValue) == status)
        }
    }

    @Test("FeatureMode: идентификатор и round-trip")
    func featureModeRoundTrip() throws {
        let mode = FeatureMode(name: "Deep Research", icon: "magnifyingglass")
        #expect(mode.id == "Deep Research")
        let data = try JSONEncoder().encode([mode])
        let decoded = try JSONDecoder().decode([FeatureMode].self, from: data)
        #expect(decoded == [mode])
    }
}