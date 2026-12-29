import Foundation

/// Ответ OpenAI-совместимого провайдера (книга, п. 3.3): один чанк SSE или
/// целое тело без стрима. Та же модель понимает форму Ollama `/api/chat`
/// (`message` и `done_reason` на верхнем уровне).
///
/// Модель строится из `JSONValue`, поэтому значение неожиданного вида в одном
/// поле не роняет весь ответ, а незнакомые поля остаются в `extra`.
package struct ChatCompletionChunk: Equatable, Sendable, Decodable {
    package var model: String?
    package var choices: [ChatCompletionChoice]
    /// Ollama `/api/chat`: сообщение на верхнем уровне.
    package var message: ChatCompletionMessage?
    /// Ollama: причина остановки на верхнем уровне.
    package var doneReason: String?
    package var usage: ProviderUsage?
    /// Ошибка внутри ответа с HTTP 200 или внутри SSE.
    package var error: ProviderError?
    /// Канал размышлений на верхнем уровне (так шлют некоторые шлюзы).
    package var reasoning: String?
    /// Поля, которых модель не знает.
    package var extra: [String: JSONValue]

    private static let knownKeys = Set(["model", "choices", "message", "done_reason", "usage", "error"])
        .union(ProviderReasoning.keys)

    /// - Input: разобранный JSON.
    /// - Output: модель ответа или nil, если на верхнем уровне не объект.
    /// - What: читает выбор, сообщение, usage, ошибку и размышления.
    /// - Dependencies: `ChatCompletionChoice`, `ChatCompletionMessage`,
    ///   `ProviderUsage`, `ProviderError`, `ProviderReasoning`.
    package init?(json: JSONValue) {
        guard let object = json.objectValue else { return nil }
        model = object["model"]?.stringValue
        choices = (object["choices"]?.arrayValue ?? []).compactMap(ChatCompletionChoice.init(json:))
        message = object["message"].flatMap(ChatCompletionMessage.init(json:))
        doneReason = object["done_reason"]?.stringValue
        usage = object["usage"].flatMap(ProviderUsage.init(json:))
        error = object["error"].flatMap(ProviderError.init(json:))
        reasoning = ProviderReasoning.text(in: object)
        extra = JSONValue.unknownFields(of: object, known: Self.knownKeys)
    }

    /// - Input: декодер.
    /// - Output: модель ответа.
    /// - What: не-объект на верхнем уровне — ошибка разбора.
    /// - Dependencies: `JSONValue`, `init(json:)`.
    package init(from decoder: Decoder) throws {
        let json = try JSONValue(from: decoder)
        guard let chunk = Self(json: json) else {
            throw DecodingError.typeMismatch(
                ChatCompletionChunk.self,
                .init(codingPath: decoder.codingPath, debugDescription: "ответ провайдера — не объект JSON"))
        }
        self = chunk
    }

    /// - Input: байты ответа.
    /// - Output: модель ответа.
    /// - What: бросает ошибку для не-JSON тела (HTML страницы шлюза и т. п.).
    /// - Dependencies: `JSONValue.decode`.
    package static func decode(_ data: Data) throws -> ChatCompletionChunk {
        try JSONDecoder().decode(ChatCompletionChunk.self, from: data)
    }
}

/// Один `choices[i]`: потоковая `delta` или целое `message`.
package struct ChatCompletionChoice: Equatable, Sendable {
    package var index: Int?
    package var delta: ChatCompletionMessage?
    package var message: ChatCompletionMessage?
    /// Как прислал провайдер (может быть пустой строкой).
    package var finishReason: String?
    package var extra: [String: JSONValue]

    private static let knownKeys: Set<String> = ["index", "delta", "message", "finish_reason"]

    /// - Input: JSON одного выбора.
    /// - Output: выбор или nil для не-объекта.
    /// - What: читает delta, message и finish_reason.
    /// - Dependencies: `ChatCompletionMessage`.
    package init?(json: JSONValue) {
        guard let object = json.objectValue else { return nil }
        index = object["index"]?.intValue
        delta = object["delta"].flatMap(ChatCompletionMessage.init(json:))
        message = object["message"].flatMap(ChatCompletionMessage.init(json:))
        finishReason = object["finish_reason"]?.stringValue
        extra = JSONValue.unknownFields(of: object, known: Self.knownKeys)
    }
}

/// Сообщение ассистента: потоковая дельта или полный ответ.
package struct ChatCompletionMessage: Equatable, Sendable {
    package var role: String?
    /// `content` как прислан: строка, массив блоков или null.
    package var content: JSONValue?
    package var reasoning: String?
    package var toolCalls: [ToolCallDelta]
    package var extra: [String: JSONValue]

    private static let knownKeys = Set(["role", "content", "tool_calls"])
        .union(ProviderReasoning.keys)

    /// - Input: JSON сообщения.
    /// - Output: сообщение или nil для не-объекта.
    /// - What: читает роль, содержимое, размышления и вызовы инструментов.
    /// - Dependencies: `ProviderReasoning`, `ToolCallDelta`.
    package init?(json: JSONValue) {
        guard let object = json.objectValue else { return nil }
        role = object["role"]?.stringValue
        content = object["content"]
        reasoning = ProviderReasoning.text(in: object)
        toolCalls = (object["tool_calls"]?.arrayValue ?? []).compactMap(ToolCallDelta.init(json:))
        extra = JSONValue.unknownFields(of: object, known: Self.knownKeys)
    }

    /// Содержимое, если это строка (полный ответ OpenAI).
    package var plainContent: String? {
        content?.stringValue
    }

    /// Видимый текст: строка или склейка текстовых блоков
    /// (`[{type: "text", text: …}]`, так стримят некоторые шлюзы).
    package var text: String? {
        ProviderText.value(content)
    }
}

/// Один `tool_calls[i]`: в стриме — кусок вызова, в полном ответе — вызов целиком.
package struct ToolCallDelta: Equatable, Sendable {
    package var index: Int?
    package var id: String?
    package var type: String?
    package var name: String?
    /// Кусок аргументов (JSON-текст). Аргументы-объект приводятся к тексту JSON.
    package var arguments: String?
    package var extra: [String: JSONValue]
    /// Незнакомые поля `function` для инспекции разобранного ответа, не аргументы вызова.
    package let functionExtra: [String: JSONValue]

    private static let knownKeys: Set<String> = ["index", "id", "type", "function"]
    private static let knownFunctionKeys: Set<String> = ["name", "arguments"]

    /// - Input: поля вызова, внешние и вложенные расширения отдельно.
    /// - Output: кусок вызова.
    /// - What: прямое построение для полного ответа и тестов.
    /// - Dependencies: нет.
    package init(index: Int? = nil, id: String? = nil, type: String? = nil,
                 name: String? = nil, arguments: String? = nil, extra: [String: JSONValue] = [:],
                 functionExtra: [String: JSONValue] = [:]) {
        self.index = index
        self.id = id
        self.type = type
        self.name = name
        self.arguments = arguments
        self.extra = extra
        self.functionExtra = functionExtra
    }

    /// - Input: два куска вызова.
    /// - Output: прежнее равенство до добавления диагностических расширений `function`.
    /// - What: дополнительные сведения доступны отдельно и не меняют сравнение чанков.
    /// - Dependencies: нет.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.index == rhs.index && lhs.id == rhs.id && lhs.type == rhs.type
            && lhs.name == rhs.name && lhs.arguments == rhs.arguments && lhs.extra == rhs.extra
    }

    /// - Input: JSON одного вызова.
    /// - Output: кусок вызова или nil для не-объекта.
    /// - What: читает index, id и `function.name/arguments`, сохраняя незнакомые поля `function` отдельно.
    /// - Dependencies: `JSONValue.jsonText`.
    package init?(json: JSONValue) {
        guard let object = json.objectValue else { return nil }
        let function = object["function"]?.objectValue ?? [:]
        let arguments: String?
        switch function["arguments"] {
        case .string(let text)?: arguments = text
        case .object?, .array?: arguments = function["arguments"]?.jsonText
        default: arguments = nil
        }
        self.init(index: object["index"]?.intValue,
                  id: object["id"]?.stringValue,
                  type: object["type"]?.stringValue,
                  name: function["name"]?.stringValue,
                  arguments: arguments,
                  extra: JSONValue.unknownFields(of: object, known: Self.knownKeys),
                  functionExtra: JSONValue.unknownFields(of: function, known: Self.knownFunctionKeys))
    }
}

/// Учёт токенов провайдера. Терпит строки вместо чисел.
package struct ProviderUsage: Equatable, Sendable {
    // Retain field presence so a later partial SSE snapshot can distinguish
    // an unreported count from a reported zero. Non-stream callers still see zero.
    private var reportedPromptTokens: Int?
    private var reportedCompletionTokens: Int?
    package var promptTokens: Int { reportedPromptTokens ?? 0 }
    package var completionTokens: Int { reportedCompletionTokens ?? 0 }
    package var costUSD: Double?
    package var providerID: String?
    /// Exact facts from this frame; the optional diagnostic is never filled by
    /// retainingOmitted, or used for quota, retry, routing or billing estimates.
    package let recordedCacheUsage: ProviderCacheUsageEvidence
    /// Independent exact fields from this event, never retained or estimated for diagnostics.
    package let ordinaryAttemptUsage: OrdinaryAttemptDiagnostics.Usage
    package var extra: [String: JSONValue]

    private static let knownKeys: Set<String> = [
        "prompt_tokens", "completion_tokens", "cost_usd", "cost", "provider_id",
    ]

    /// - Input: JSON блока `usage`.
    /// - Output: учёт или nil для не-объекта.
    /// - What: отсутствующее число токенов — ноль.
    /// - Dependencies: `JSONValue.intValue`, `JSONValue.doubleValue`.
    package init?(json: JSONValue) {
        guard let object = json.objectValue else { return nil }
        reportedPromptTokens = object["prompt_tokens"]?.intValue
        reportedCompletionTokens = object["completion_tokens"]?.intValue
        costUSD = object["cost_usd"]?.doubleValue ?? object["cost"]?.doubleValue
        providerID = object["provider_id"]?.stringValue
        recordedCacheUsage = ProviderCacheUsageEvidence(usage: object)
        ordinaryAttemptUsage = OrdinaryAttemptDiagnostics.Usage(wireUsage: object)
        extra = JSONValue.unknownFields(of: object, known: Self.knownKeys)
    }

    /// - Input: preceding snapshot from the same physical response and identity.
    /// - Output: current snapshot with only omitted values carried forward.
    /// - What: provider snapshots are cumulative, not additive; zero is an explicit report.
    /// - Dependencies: none.
    package func retainingOmitted(from previous: Self?) -> Self {
        guard let previous else { return self }
        var merged = self
        merged.reportedPromptTokens = reportedPromptTokens ?? previous.reportedPromptTokens
        merged.reportedCompletionTokens = reportedCompletionTokens ?? previous.reportedCompletionTokens
        merged.costUSD = UsageCostSafety.sanitized(costUSD) ?? previous.costUSD
        if providerID?.isEmpty != false { merged.providerID = previous.providerID }
        return merged
    }
}

/// Ошибка, которую провайдер прислал в теле: `{"error": {...}}` или `{"error": "…"}`.
package struct ProviderError: Equatable, Sendable {
    package var message: String
    package var code: String?
    package var extra: [String: JSONValue]

    private static let knownKeys: Set<String> = ["message", "code"]

    /// - Input: значение поля `error`.
    /// - Output: ошибка или nil (пустая строка и null — не ошибка).
    /// - What: текст из `message`, иначе из `code`, иначе «provider error».
    /// - Dependencies: `JSONValue.argumentText`.
    package init?(json: JSONValue) {
        switch json {
        case .string(let text) where !text.isEmpty:
            message = text
            code = nil
            extra = [:]
        case .object(let object):
            code = object["code"]?.argumentText
            message = object["message"]?.stringValue ?? code ?? "provider error"
            extra = JSONValue.unknownFields(of: object, known: Self.knownKeys)
        default:
            return nil
        }
    }
}

/// Текст поля `content`: строка или массив текстовых блоков.
package enum ProviderText {
    /// - Input: значение `content`.
    /// - Output: склеенный текст или nil.
    /// - What: блок с `text` или `content`; блоки без текста (картинки) пропускаются.
    /// - Dependencies: нет.
    package static func value(_ raw: JSONValue?) -> String? {
        switch raw {
        case .string(let text)?:
            return text
        case .array(let blocks)?:
            let joined = blocks.compactMap { $0["text"]?.stringValue ?? $0["content"]?.stringValue }.joined()
            return joined.isEmpty ? nil : joined
        default:
            return nil
        }
    }
}

/// Канал размышлений: провайдеры пишут его по-разному.
package enum ProviderReasoning {
    /// Известные написания поля, в порядке предпочтения.
    package static let keys: [String] = ["reasoning_content", "reasoning", "thinking"]

    /// - Input: объект сообщения или ответа.
    /// - Output: первый непустой текст размышлений или nil.
    /// - What: незнакомая форма пропускается, а не роняет ответ.
    /// - Dependencies: `value(_:)`.
    package static func text(in object: [String: JSONValue]) -> String? {
        for key in keys {
            if let text = value(object[key]), !text.isEmpty { return text }
        }
        return nil
    }

    /// Записи вида `reasoning_details` (например, `reasoning.encrypted` у
    /// mercury-3) несут непрозрачный токен, а не текст: показывать нечего.
    /// Размышления показываются только настоящим текстом (решение владельца
    /// 2026-10-31).
    /// - Input: значение поля.
    /// - Output: текст или nil.
    /// - What: строка; объект с `text/content/summary`; массив без повторов,
    ///   склеенный пустой строкой.
    /// - Dependencies: нет.
    package static func value(_ raw: JSONValue?) -> String? {
        switch raw {
        case .string(let text)?:
            return text
        case .object(let object)?:
            for key in ["text", "content", "summary"] {
                if let text = object[key]?.stringValue, !text.isEmpty { return text }
            }
            return nil
        case .array(let items)?:
            var chunks: [String] = []
            for item in items {
                guard let text = value(item), !text.isEmpty else { continue }
                if !chunks.contains(text) { chunks.append(text) }
            }
            return chunks.isEmpty ? nil : chunks.joined(separator: "\n\n")
        default:
            return nil
        }
    }
}
