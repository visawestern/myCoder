import Foundation

import MyCoderCore
/// Адаптер прямого OpenAI-совместимого транспорта к `ChatTransport` (книга,
/// п. 3.1): тонкая обёртка над `DirectChatStreamer`, без логики хода.
package struct DirectChatStreamTransport: ChatTransport {
    package let baseURL: String
    package let apiKey: String?
    package let session: URLSession?
    private let silenceClock: StreamSilenceClock
    /// Гейт квот приложения (nil — без учёта квот).
    private let quotaGate: QuotaGate?

    /// - Input: адрес, ключ, сессия URL, часы тишины, гейт квот.
    /// - Output: транспорт.
    /// - What: запоминает параметры.
    /// - Dependencies: нет.
    package init(baseURL: String, apiKey: String?, session: URLSession? = nil,
                 silenceClock: StreamSilenceClock = .live, quotaGate: QuotaGate? = nil) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.session = session
        self.silenceClock = silenceClock
        self.quotaGate = quotaGate
    }

    /// - Input: запрос шага (сообщения, модель, параметры, tools).
    /// - Output: поток событий транспорта.
    /// - What: стримит ответ через `DirectChatStreamer`, отдавая текст
    ///   накопленным, reasoning и usage порциями, затем вызовы и финал;
    ///   завершение потока отменяет сетевой запрос.
    /// - Dependencies: `DirectChatStreamer`.
    package func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var lastReasoningLength = 0
                    var progress = StreamingToolProgress()
                    let result = try await DirectChatStreamer.stream(
                        baseURL: baseURL,
                        apiKey: apiKey,
                        model: request.model,
                        messages: request.messages,
                        parameters: request.parameters,
                        silenceClock: silenceClock,
                        tools: request.tools,
                        quotaGate: quotaGate,
                        session: session,
                        onNotice: { continuation.yield(.notice($0)) },
                        onToolsRejected: { continuation.yield(.textToolFallback) },
                        onSilence: { if let status = $0 { continuation.yield(.console(status)) } },
                        onSilenceCard: { continuation.yield(.notice($0)) },
                        onConsole: { continuation.yield(.console($0)) },
                        onOutputLimitWarning: { continuation.yield(.outputLimitWarning) },
                        onUpdate: { update in
                            continuation.yield(.text(update.content))
                            progress.publish(update, to: continuation)
                            if update.reasoning.count > lastReasoningLength {
                                let delta = String(update.reasoning.dropFirst(lastReasoningLength))
                                lastReasoningLength = update.reasoning.count
                                continuation.yield(.reasoning(delta))
                            }
                            if let usage = update.usage { continuation.yield(.usage(usage)) }
                        })
                    // Текстовая эмуляция тоже часть протокола: завершённые
                    // блоки вызова нормализуются в то же событие, но только
                    // без нативных вызовов в ответе и когда ответ не обрезан
                    // лимитом (п. 1.1, 2.1).
                    for call in TransportToolCalls.resolve(
                        native: result.toolCalls, content: result.content, finishReason: result.finishReason) {
                        continuation.yield(.toolCall(call))
                    }
                    if let usage = result.usage { continuation.yield(.usage(usage)) }
                    continuation.yield(.finish(reason: result.finishReason))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension StreamingToolProgress {
    /// - Input: срез ответа и приёмник событий транспорта.
    /// - Output: карточки и строки прогресса без сырых аргументов.
    /// - What: общий путь прямого транспорта и транспорта ротации.
    /// - Dependencies: StreamingToolProgress.update, TransportEvent.
    mutating func publish(_ update: DirectChatStreamUpdate,
                          to sink: AsyncThrowingStream<TransportEvent, Error>.Continuation) {
        let wasActive = !cards.isEmpty
        let wasCut = cards.contains(where: \.truncatedByLimit)
        let lines = self.update(text: update.content, calls: update.nativeCalls, cut: update.cutByOutputLimit)
        if wasActive || !cards.isEmpty { sink.yield(.toolProgress(cards)) }
        // Следующая итерация очищает живую карточку. Оставляем причину
        // прерывания в истории без содержимого файла и аргументов вызова.
        if update.cutByOutputLimit && !wasCut {
            let titles = cards.filter(\.truncatedByLimit).map(\.truncatedHeadline)
            if !titles.isEmpty { sink.yield(.notice(titles.joined(separator: "\n"))) }
        }
        for line in lines { sink.yield(.console(line)) }
    }
}
