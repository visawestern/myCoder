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
    /// - Dependencies: DirectTransportAttempt.
    package func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        DirectTransportAttempt.events { continuation in
            let attempt = DirectTransportAttempt(
                baseURL: baseURL, apiKey: apiKey, providerID: nil,
                model: request.model, parameters: request.parameters,
                session: session, quotaGate: quotaGate,
                fallbackTransport: URLSessionDirectChatTransport(session: session ?? .shared),
                silenceClock: silenceClock)
            return try await attempt.send(request, to: continuation)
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
