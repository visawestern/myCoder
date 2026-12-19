import Foundation

import MyCoderCore
import MyCoderStorage
/// Independent, bundled model metadata catalog generated from the public
/// models.dev registry cached by OpenCode. The app never guesses values: a
/// missing entry stays missing and can be filled manually per provider/model.
package struct ModelMetadataCatalog: Sendable {
    package struct Entry: Decodable, Sendable {
        package let id: String
        package let name: String?
        package let context: Int?
        package let output: Int?
        package let reasoning: Bool?
        package let toolCall: Bool?
        package let vision: Bool?
        package let imageGen: Bool?
        package let plan: Bool?
        package let efforts: [String]?
        package let costInput: Double?
        package let costOutput: Double?

        package init(id: String, name: String? = nil, context: Int? = nil, output: Int? = nil, reasoning: Bool? = nil, toolCall: Bool? = nil, vision: Bool? = nil, imageGen: Bool? = nil, plan: Bool? = nil, efforts: [String]? = nil, costInput: Double? = nil, costOutput: Double? = nil) {
            self.id = id
            self.name = name
            self.context = context
            self.output = output
            self.reasoning = reasoning
            self.toolCall = toolCall
            self.vision = vision
            self.imageGen = imageGen
            self.plan = plan
            self.efforts = efforts
            self.costInput = costInput
            self.costOutput = costOutput
        }

    }

    private struct Document: Decodable {
        package let models: [String: Entry]
    }

    private let models: [String: Entry]

    package init(data: Data) {
        let document = (try? JSONDecoder().decode(Document.self, from: data))
        models = document?.models ?? [:]
    }

    /// Справочник из ресурсов приложения. Неизменяемая таблица, а не
    /// сервис с состоянием (книга, п. 3.4): читается один раз, делить её
    /// между чатами и тестами безопасно.
    package static let bundled: ModelMetadataCatalog = {
        // The catalog ships as a SwiftPM target resource (module bundle), but a
        // hand-assembled app bundle can also place it in Contents/Resources.
        // Try both so a packaging change cannot silently empty the catalog.
        let candidates = [
            AgentResourceCatalog.locateResource(named: "model_metadata", ext: "json", preferred: AgentResourceCatalog.catalogBundle),
            Bundle.main.url(forResource: "model_metadata", withExtension: "json")
        ].compactMap { $0 }
        guard let url = candidates.first,
              let data = try? Data(contentsOf: url) else {
            // Never fail silently: without the catalog every model would show
            // "Not reported" and look like missing provider data.
            FileHandle.standardError.write(
                Data("model_metadata.json is missing from the app bundle; model metadata falls back to provider responses and user overrides.\n".utf8)
            )
            return ModelMetadataCatalog(models: [:])
        }
        return ModelMetadataCatalog(data: data)
    }()

    /// - Input: id модели.
    /// - Output: метаданные модели или nil.
    /// - What: ищет entry и строит variants из efforts.
    /// - Dependencies: `entry(for:)`, `MimoProviderModel`.
    package func lookup(modelID: String) -> MimoProviderModel? {
        guard let entry = entry(for: modelID) else { return nil }
        var variants: [String: MimoModelVariant]?
        if let efforts = entry.efforts, !efforts.isEmpty {
            variants = Dictionary(uniqueKeysWithValues: efforts.map {
                ($0, MimoModelVariant(reasoningEffort: $0))
            })
        }
        let cost: MimoModelCost? = {
            guard entry.costInput != nil || entry.costOutput != nil else { return nil }
            return MimoModelCost(input: entry.costInput, output: entry.costOutput)
        }()
        return MimoProviderModel(
            id: entry.id,
            name: entry.name,
            providerID: nil,
            capabilities: MimoModelCapabilities(
                reasoning: entry.reasoning,
                toolcall: entry.toolCall,
                plan: entry.plan,
                vision: entry.vision,
                imagegen: entry.imageGen
            ),
            variants: variants,
            limit: (entry.context != nil || entry.output != nil)
                ? MimoModelLimit(context: entry.context, output: entry.output)
                : nil,
            cost: cost
        )
    }

    /// - Input: id модели.
    /// - Output: запись каталога или nil.
    /// - What: перебирает кандидатов и берёт первое совпадение.
    /// - Dependencies: `candidates(for:)`.
    package func entry(for modelID: String) -> Entry? {
        for candidate in Self.candidates(for: modelID) {
            if let match = models[candidate] { return match }
        }
        return nil
    }

    /// - Input: id модели.
    /// - Output: варианты ключа для поиска.
    /// - What: lowercase, добавляет хвост после `/` и другие формы.
    /// - Dependencies: нет.
    package static func candidates(for modelID: String) -> [String] {
        let raw = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !raw.isEmpty else { return [] }
        var seeds: [String] = [raw]
        if let slash = raw.lastIndex(of: "/") {
            seeds.append(String(raw[raw.index(after: slash)...]))
        }
        var result: [String] = []
        for seed in seeds {
            let value = seed
            var pending = [value]
            var seen = Set<String>()
            while let current = pending.popLast() {
                guard seen.insert(current).inserted else { continue }
                result.append(current)
                for suffix in [":free", "-free", ":latest", "-latest"] where current.hasSuffix(suffix) {
                    pending.append(String(current.dropLast(suffix.count)))
                }
                if let dateRange = current.range(of: #"[-:]\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) {
                    pending.append(String(current[..<dateRange.lowerBound]))
                }
                if let compactDate = current.range(of: #"[-:]\d{8}$"#, options: .regularExpression) {
                    pending.append(String(current[..<compactDate.lowerBound]))
                }
            }
        }
        return result
    }
    package init(models: [String: Entry]) {
        self.models = models
    }

}

package struct ModelMetadataOverride: Codable, Equatable, Sendable {
    package var context: Int?
    package var output: Int?
    package var reasoning: Bool?
    package var toolCall: Bool?
    package var vision: Bool?
    package var imageGen: Bool?
    package var plan: Bool?
    package var efforts: [String]?

    package init(
        context: Int? = nil,
        output: Int? = nil,
        reasoning: Bool? = nil,
        toolCall: Bool? = nil,
        vision: Bool? = nil,
        imageGen: Bool? = nil,
        plan: Bool? = nil,
        efforts: [String]? = nil
    ) {
        self.context = context
        self.output = output
        self.reasoning = reasoning
        self.toolCall = toolCall
        self.vision = vision
        self.imageGen = imageGen
        self.plan = plan
        self.efforts = efforts
    }

    package var isEmpty: Bool {
        context == nil && output == nil && reasoning == nil && toolCall == nil
            && vision == nil && imageGen == nil && plan == nil && efforts == nil
    }
}

package enum ModelMetadataStore {
    package static let storageKey = "com.mycoder.modelMetadataOverrides"
    private static let separator = "\u{1F}"

    /// - Input: id провайдера и модели.
    /// - Output: составной ключ.
    /// - What: склеивает через `separator`.
    /// - Dependencies: `separator`.
    package static func key(providerID: String, modelID: String) -> String {
        providerID + separator + modelID
    }

    /// - Input: defaults.
    /// - Output: карта override или [:].
    /// - What: декодирует JSON по storageKey.
    /// - Dependencies: `storageKey`, `JSONDecoder`.
    package static func loadAll(defaults: UserDefaults = .standard) -> [String: ModelMetadataOverride] {
        guard let data = defaults.data(forKey: storageKey),
              let map = try? JSONDecoder().decode([String: ModelMetadataOverride].self, from: data) else {
            return [:]
        }
        return map
    }

    /// - Input: id провайдера/модели, defaults.
    /// - Output: override или nil.
    /// - What: читает карту по составному ключу.
    /// - Dependencies: `loadAll`, `key`.
    package static func override(
        providerID: String,
        modelID: String,
        defaults: UserDefaults = .standard
    ) -> ModelMetadataOverride? {
        loadAll(defaults: defaults)[key(providerID: providerID, modelID: modelID)]
    }

    /// - Input: override, id провайдера/модели, defaults.
    /// - Output: нет.
    /// - What: кладёт override в карту по составному ключу и сохраняет.
    /// - Dependencies: `loadAll`, `saveAll`, `key`.
    package static func set(
        _ override: ModelMetadataOverride,
        providerID: String,
        modelID: String,
        defaults: UserDefaults = .standard
    ) {
        var map = loadAll(defaults: defaults)
        if override.isEmpty {
            map.removeValue(forKey: key(providerID: providerID, modelID: modelID))
        } else {
            map[key(providerID: providerID, modelID: modelID)] = override
        }
        if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: storageKey)
        }
        // C6: бейдж контекста читает store напрямую — будим чат, чтобы
        // лимит/процент пересчитались сразу после правки параметров.
        NotificationCenter.default.post(name: .modelMetadataChanged, object: nil)
    }

    /// - Input: id провайдера/модели и defaults.
    /// - Output: нет.
    /// - What: удаляет запись из карты и весь ключ, если карта пуста.
    /// - Dependencies: `loadAll`, `key`, `storageKey`.
    package static func clear(providerID: String, modelID: String, defaults: UserDefaults = .standard) {
        var map = loadAll(defaults: defaults)
        map.removeValue(forKey: key(providerID: providerID, modelID: modelID))
        if map.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: storageKey)
        }
        NotificationCenter.default.post(name: .modelMetadataChanged, object: nil)
    }
}

package enum ModelMetadataResolver {
    /// - Input: id модели/провайдера, серверная модель, каталог.
    /// - Output: итоговые метаданные модели.
    /// - What: сводит серверные данные, каталог и пользовательский override.
    /// - Dependencies: `ModelMetadataCatalog`, `MimoProviderModel`.
    package static func resolve(
        modelID: String,
        providerID: String,
        serverModel: MimoProviderModel?,
        catalog: ModelMetadataCatalog = .bundled,
        override: ModelMetadataOverride? = nil
    ) -> MimoProviderModel? {
        let base = serverModel ?? catalog.lookup(modelID: modelID)
        guard let override else { return base }
        guard base != nil || !override.isEmpty else { return nil }

        let baseCapabilities = base?.capabilities
        let capabilities = MimoModelCapabilities(
            reasoning: override.reasoning ?? baseCapabilities?.reasoning,
            toolcall: override.toolCall ?? baseCapabilities?.toolcall,
            plan: override.plan ?? baseCapabilities?.plan,
            vision: override.vision ?? baseCapabilities?.vision,
            imagegen: override.imageGen ?? baseCapabilities?.imagegen
        )
        let limit: MimoModelLimit? = {
            guard override.context != nil || override.output != nil
                    || base?.limit?.context != nil || base?.limit?.output != nil else { return nil }
            return MimoModelLimit(
                context: override.context ?? base?.limit?.context,
                output: override.output ?? base?.limit?.output
            )
        }()
        let variants: [String: MimoModelVariant]? = {
            guard let efforts = override.efforts else { return base?.variants }
            guard !efforts.isEmpty else { return nil }
            return Dictionary(uniqueKeysWithValues: efforts.map {
                ($0, MimoModelVariant(reasoningEffort: $0))
            })
        }()

        return MimoProviderModel(
            id: base?.id ?? modelID,
            name: base?.name,
            providerID: base?.providerID ?? providerID,
            capabilities: capabilities,
            variants: variants,
            limit: limit,
            cost: base?.cost
        )
    }
}


