import Foundation

/// Ответы провайдеров для тестов разбора (книга, п. 3.3).
///
/// Формы взяты из документации OpenAI Chat Completions, OpenRouter и Ollama
/// `/api/chat` и из случаев, которые встречались в работе (ошибка внутри SSE,
/// обрыв лимитом вывода у kitani). Поля, которых модель не знает
/// (`system_fingerprint`, `provider`, `logprobs`, счётчики Ollama), оставлены
/// намеренно: разбор не должен на них спотыкаться.
enum ProviderWireFixtures {

    /// OpenAI: стрим с текстом, вызовом инструмента кусками, причиной и usage.
    static let openAIStream: [String] = [
        #"data: {"id":"chatcmpl-1","object":"chat.completion.chunk","created":1734600000,"model":"gpt-4o-mini","system_fingerprint":"fp_0aa8d3e20b","choices":[{"index":0,"delta":{"role":"assistant","content":"","refusal":null},"logprobs":null,"finish_reason":null}]}"#,
        #"data: {"id":"chatcmpl-1","object":"chat.completion.chunk","created":1734600000,"model":"gpt-4o-mini","system_fingerprint":"fp_0aa8d3e20b","choices":[{"index":0,"delta":{"content":"Читаю "},"logprobs":null,"finish_reason":null}]}"#,
        #"data: {"id":"chatcmpl-1","object":"chat.completion.chunk","created":1734600000,"model":"gpt-4o-mini","system_fingerprint":"fp_0aa8d3e20b","choices":[{"index":0,"delta":{"content":"файл."},"logprobs":null,"finish_reason":null}]}"#,
        #"data: {"id":"chatcmpl-1","object":"chat.completion.chunk","created":1734600000,"model":"gpt-4o-mini","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_abc","type":"function","function":{"name":"read_file","arguments":""}}]},"logprobs":null,"finish_reason":null}]}"#,
        #"data: {"id":"chatcmpl-1","object":"chat.completion.chunk","created":1734600000,"model":"gpt-4o-mini","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"path\":"}}]},"logprobs":null,"finish_reason":null}]}"#,
        #"data: {"id":"chatcmpl-1","object":"chat.completion.chunk","created":1734600000,"model":"gpt-4o-mini","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"main.swift\"}"}}]},"logprobs":null,"finish_reason":null}]}"#,
        #"data: {"id":"chatcmpl-1","object":"chat.completion.chunk","created":1734600000,"model":"gpt-4o-mini","choices":[{"index":0,"delta":{},"logprobs":null,"finish_reason":"tool_calls"}]}"#,
        #"data: {"id":"chatcmpl-1","object":"chat.completion.chunk","created":1734600000,"model":"gpt-4o-mini","choices":[],"usage":{"prompt_tokens":812,"completion_tokens":41,"total_tokens":853,"prompt_tokens_details":{"cached_tokens":0}}}"#,
        "data: [DONE]",
    ]

    /// OpenRouter: размышления отдельным полем, стоимость и имя провайдера в usage.
    static let openRouterStream: [String] = [
        ": OPENROUTER PROCESSING",
        #"data: {"id":"gen-1","provider":"Chutes","model":"deepseek/deepseek-r1:free","object":"chat.completion.chunk","created":1734600001,"choices":[{"index":0,"delta":{"role":"assistant","content":"","reasoning":"Нужно посмотреть тесты."},"finish_reason":null,"native_finish_reason":null,"logprobs":null}]}"#,
        #"data: {"id":"gen-1","provider":"Chutes","model":"deepseek/deepseek-r1:free","object":"chat.completion.chunk","created":1734600001,"choices":[{"index":0,"delta":{"role":"assistant","content":"Тесты зелёные.","reasoning":null},"finish_reason":"stop","native_finish_reason":"stop","logprobs":null}]}"#,
        #"data: {"id":"gen-1","provider":"Chutes","model":"deepseek/deepseek-r1:free","object":"chat.completion.chunk","created":1734600001,"choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null,"native_finish_reason":null,"logprobs":null}],"usage":{"prompt_tokens":120,"completion_tokens":18,"total_tokens":138,"cost":0.000042,"is_byok":false}}"#,
        "data: [DONE]",
    ]

    /// OpenRouter: ошибка лимита внутри стрима с HTTP 200.
    static let openRouterStreamError: [String] = [
        #"data: {"id":"gen-2","provider":"Chutes","model":"deepseek/deepseek-r1:free","object":"chat.completion.chunk","created":1734600002,"choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}"#,
        #"data: {"error":{"code":429,"message":"Rate limit exceeded: free-models-per-day","metadata":{"headers":{"X-RateLimit-Limit":"50"}}},"user_id":"user_1"}"#,
    ]

    /// Полный ответ с HTTP 200, в котором вместо ответа ошибка шлюза.
    static let errorIn200Body = #"{"error":{"message":"Upstream provider returned 502","code":502,"metadata":{"provider_name":"Chutes"}},"user_id":"user_1"}"#

    /// kitani: полный ответ, оборванный лимитом вывода (1024 токена по умолчанию).
    static let kitaniLengthCut = #"{"id":"chatcmpl-k1","object":"chat.completion","created":1734600003,"model":"kitani/coder","choices":[{"index":0,"message":{"role":"assistant","content":"Вот первая часть файла","tool_calls":null},"finish_reason":"length"}],"usage":{"prompt_tokens":"2048","completion_tokens":"1024","total_tokens":"3072"}}"#

    /// Ollama `/api/chat` без стрима: размышления в `message.thinking`.
    static let ollamaChat = #"{"model":"qwen3:8b","created_at":"2024-12-19T10:00:00.000Z","message":{"role":"assistant","content":"Готово.","thinking":"Проверяю, что файл существует."},"done_reason":"stop","done":true,"total_duration":1534000000,"load_duration":12000000,"prompt_eval_count":64,"prompt_eval_duration":120000000,"eval_count":12,"eval_duration":340000000}"#

    /// Вызов, у которого аргументы пришли объектом, а не строкой JSON.
    static let objectArguments = #"{"choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"read_file","arguments":{"path":"a.swift","limit":20,"follow":true}}}]},"finish_reason":"tool_calls"}]}"#

    /// Поля неожиданного вида: разбор должен пропустить их, а не упасть.
    static let oddTypes = #"{"model":42,"usage":"n/a","choices":[{"index":"0","delta":{"content":"x"},"finish_reason":7,"logprobs":{"content":[]}}]}"#

    /// Все целые тела и все `data:`-кадры (без `[DONE]`), для проверки без потерь.
    static var allPayloads: [String] {
        let frames = (openAIStream + openRouterStream + openRouterStreamError)
            .filter { $0.hasPrefix("data: {") }
            .map { String($0.dropFirst("data: ".count)) }
        return frames + [errorIn200Body, kitaniLengthCut, ollamaChat, objectArguments, oddTypes]
    }
}
