import Testing
import Foundation
import Synchronization
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 1.3: три разных случая тишины стрима, проверенные через
/// `URLProtocol`-фейк по сценарию и виртуальные часы сторожа (без сети и без
/// настоящего ожидания минут):
/// - живой сокет, одни `: ping` без текста — «модель молчит», без карточки и
///   без самостоятельного переподключения;
/// - ни байта (даже без заголовков) — статус «нет данных» и карточка, ход идёт;
/// - обрыв без [DONE] — статус и переподключение по политике повторов, не
///   дожидаясь решения по карточке; «Стоп» прерывает паузу.
///
/// Тексты статусов сверяются по меткам, одинаковым в обоих языках
/// («keep-alive», «[DONE]», «URLError»): язык рантайма глобальный, и соседний
/// набор может временно включить русский.
@MainActor
@Suite("Direct chat streaming — тишина и обрывы (книга, п. 1.3)")
struct DirectChatStreamerSilenceTests {

    /// Шаг сценария фейкового сервера.
    enum Step: Sendable {
        /// Отдать байты (заголовки ответа уходят перед первой отдачей).
        case send(String)
        case sendBytes(Data)
        /// Выполнить действие теста (например, сдвинуть виртуальные часы).
        case run(@Sendable () -> Void)
        /// Подождать условия (не дольше 10 с настоящего времени).
        case waitUntil(@Sendable () -> Bool)
        /// Оборвать соединение ошибкой сокета.
        case fail(URLError.Code)
    }

    /// Фейк провайдера: каждый запрос к хосту получает следующий сценарий
    /// (последний повторяется). Сценарий играется в фоновой очереди, чтобы
    /// поток `URLProtocol` не блокировался ожиданием.
    final class ScriptedSSEProtocol: URLProtocol {
        private static let scripts = Mutex<[String: [[Step]]]>([:])
        private static let counts = Mutex<[String: Int]>([:])
        private static let bodies = Mutex<[String: [String]]>([:])
        private static let missedWaits = Mutex<[String: [Int]]>([:])
        private let stopped = Mutex(false)

        static func register(host: String, responses: [[Step]]) {
            scripts.withLock { $0[host] = responses }
            counts.withLock { $0[host] = 0 }
        }

        /// Проверяем в контексте текущего теста, не в фоновой очереди фейка.
        /// Иначе молчаливый таймаут может отпустить следующий чанк раньше проверки.
        static func finish(host: String) {
            let missed = missedWaits.withLock { $0.removeValue(forKey: host) ?? [] }
            #expect(missed.isEmpty, "Не дождались подтверждения на шагах: \(missed)")
            scripts.withLock { _ = $0.removeValue(forKey: host) }
            counts.withLock { _ = $0.removeValue(forKey: host) }
            bodies.withLock { _ = $0.removeValue(forKey: host) }
        }

        static func requestCount(host: String) -> Int {
            counts.withLock { $0[host] ?? 0 }
        }

        static func body(host: String, at index: Int) -> String? {
            bodies.withLock { all in
                guard let list = all[host], index < list.count else { return nil }
                return list[index]
            }
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".silence.mycoder.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        /// URLSession отдаёт телу запроса поток (`httpBodyStream`), а не Data.
        private static func bodyData(of request: URLRequest) -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            let size = 4096
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: size)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            return data
        }

        override func startLoading() {
            let host = request.url?.host ?? ""
            let steps: [Step] = Self.scripts.withLock { all in
                guard var queue = all[host], !queue.isEmpty else { return [] }
                let next = queue.count > 1 ? queue.removeFirst() : queue[0]
                all[host] = queue
                return next
            }
            Self.counts.withLock { $0[host, default: 0] += 1 }
            let text = String(data: Self.bodyData(of: request), encoding: .utf8) ?? ""
            Self.bodies.withLock { $0[host, default: []].append(text) }
            DispatchQueue.global().async { self.play(steps) }
        }

        override func stopLoading() {
            stopped.withLock { $0 = true }
        }

        private var isStopped: Bool { stopped.withLock { $0 } }

        private func play(_ steps: [Step]) {
            var responded = false
            let respond = {
                guard !responded, let url = self.request.url else { return }
                responded = true
                // Как и у настоящего SSE: URLSession должен выдавать короткие
                // события до EOF, а не ждать данных для определения типа.
                let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream"])
                if let response {
                    self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                }
            }
            for (index, step) in steps.enumerated() {
                if isStopped { return }
                switch step {
                case .send(let text):
                    respond()
                    client?.urlProtocol(self, didLoad: Data(text.utf8))
                case .sendBytes(let bytes):
                    respond()
                    client?.urlProtocol(self, didLoad: bytes)
                case .run(let action):
                    action()
                case .waitUntil(let condition):
                    let deadline = Date().addingTimeInterval(10)
                    while !condition(), !isStopped, Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.002)
                    }
                    if !isStopped, !condition(), let host = request.url?.host {
                        Self.missedWaits.withLock { $0[host, default: []].append(index) }
                    }
                case .fail(let code):
                    client?.urlProtocol(self, didFailWithError: URLError(code))
                    return
                }
            }
            if isStopped { return }
            respond()
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    // MARK: - Helpers

    func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedSSEProtocol.self]
        return URLSession(configuration: config)
    }

    func uniqueHost() -> String {
        "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).silence.mycoder.test"
    }

    func chunk(_ text: String) -> String {
        "data: {\"choices\":[{\"delta\":{\"content\":\"\(text)\"}}]}\n\n"
    }

    /// Виртуальные часы сторожа: время двигает только сценарий, шаг
    /// сторожа — 2 мс настоящего времени, счётчик шагов виден тесту.
    func virtualClock(_ time: SendableBox<Date>, ticks: SendableBox<Int>) -> StreamSilenceClock {
        StreamSilenceClock(
            now: { time.value },
            tick: {
                ticks.mutate { $0 += 1 }
                try await Task.sleep(nanoseconds: 2_000_000)
            })
    }

    private func advance(_ time: SendableBox<Date>, by seconds: TimeInterval) -> Step {
        .run { time.mutate { $0.addTimeInterval(seconds) } }
    }

    // MARK: - Сценарии

    @Test("Сторож: пинги без текста — «модель молчит», без «нет данных» и без карточки")
    func watchdogKeepAliveOnlyIsModelSilence() async throws {
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let ticks = SendableBox(0)
        let statuses = SendableBox<[String?]>([])
        let cards = SendableBox(0)
        let box = StreamAttemptBox(now: { time.value })
        _ = box.ingest(chunk("Думаю"), contextBytes: 0)
        let watch = StreamSilenceWatch(
            minutes: 1, clock: virtualClock(time, ticks: ticks), reconnectSignal: nil,
            onSilence: { text in statuses.mutate { $0.append(text) } },
            onSilenceCard: { _ in cards.mutate { $0 += 1 } })
        let watcher = Task { try await DirectChatStreamer.watchSilence(box: box, watch: watch) }
        // 20 пингов по 15 с — 5 минут без текста; пинг принимается сразу после
        // сдвига часов, поэтому тишина сокета не превышает 15 с.
        for _ in 0..<20 {
            time.mutate { $0.addTimeInterval(15) }
            _ = box.ingest(": ping", contextBytes: 0)
            let seen = ticks.value
            var spins = 0
            while ticks.value < seen + 2, spins < 5_000 {
                try await Task.sleep(nanoseconds: 1_000_000)
                spins += 1
            }
        }
        watcher.cancel()
        _ = await watcher.result

        let shown = statuses.value.compactMap { $0 }
        #expect(!shown.isEmpty)
        #expect(shown.allSatisfy { $0.contains("keep-alive") })
        // Порог карточки (1 минута) по тишине модели пройден пятикратно, но
        // сокет жив — карточки нет, и сторож сам ничего не рвёт.
        #expect(cards.value == 0)
        #expect(!box.reconnectRequested)
    }

    @Test("Заголовки HTTP после тишины — ещё не SSE-пинг")
    func responseHeadersAreNotAKeepAlive() async throws {
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let box = StreamAttemptBox(now: { time.value })
        func sample() async throws -> ([String], Int) {
            let ticked = SendableBox(false)
            let statuses = SendableBox<[String]>([])
            let cards = SendableBox(0)
            let clock = StreamSilenceClock(now: { time.value }, tick: {
                if ticked.update({ old in let previous = old; old = true; return previous }) {
                    throw CancellationError()
                }
            })
            let watch = StreamSilenceWatch(
                minutes: 1, clock: clock, reconnectSignal: nil,
                onSilence: { if let text = $0 { statuses.mutate { $0.append(text) } } },
                onSilenceCard: { _ in cards.mutate { $0 += 1 } })
            try await DirectChatStreamer.watchSilence(box: box, watch: watch)
            return (statuses.value, cards.value)
        }
        time.mutate { $0.addTimeInterval(660) }
        let (before, prompts) = try await sample()
        #expect(before.count == 1)
        #expect(prompts == 1)
        box.markResponded()
        let (headers, _) = try await sample()
        #expect(headers.isEmpty)
        _ = box.ingest(": ping", contextBytes: 0)
        let (ping, _) = try await sample()
        #expect(ping.first?.contains("keep-alive") == true)
        _ = box.ingest(chunk("A"), contextBytes: 0)
        let (text, _) = try await sample()
        #expect(text.isEmpty)
    }

    @Test("Незаконченный data: после HTTP-заголовков не означает keep-alive")
    func unfinishedFirstEventAfterSilence() async throws {
        let host = uniqueHost()
        defer { ScriptedSSEProtocol.finish(host: host) }
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let statuses = SendableBox<[String?]>([])
        let cards = SendableBox(0)
        let duringPrefix = SendableBox<[String?]>([])
        let rest = String(chunk("AB").dropFirst("data: ".count))
        ScriptedSSEProtocol.register(host: host, responses: [[
            advance(time, by: 11 * 60), .waitUntil { cards.value == 1 },
            .send("data: "),
            // Дождаться отклика сторожа, пока провайдер ещё НЕ закончил
            // первую строку SSE. На ошибочной версии здесь виден keep-alive.
            .waitUntil { statuses.value.count >= 2 },
            .run { duringPrefix.set(statuses.value) },
            .send(rest + "data: [DONE]\n\n")
        ]])
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            silenceClock: virtualClock(time, ticks: SendableBox(0)), retrySleep: { _ in },
            quotaGate: nil, quotaProviders: [], session: session(),
            onSilence: { text in statuses.mutate { $0.append(text) } },
            onSilenceCard: { _ in cards.mutate { $0 += 1 } }, onUpdate: { _ in })
        #expect(duringPrefix.value.last == .some(nil))
        #expect(!duringPrefix.value.contains { $0?.contains("keep-alive") == true })
        #expect(cards.value == 1)
        #expect(ScriptedSSEProtocol.requestCount(host: host) == 1)
        #expect(result.content == "AB")
    }

    @Test("Пинги без текста через сеть: статус «модель молчит», без переподключения")
    func pingWithoutTextKeepsStreamOpen() async throws {
        let host = uniqueHost()
        defer { ScriptedSSEProtocol.finish(host: host) }
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let ticks = SendableBox(0)
        let mark = SendableBox(0)
        let updates = SendableBox<[String]>([])
        let statuses = SendableBox<[String?]>([])
        let cards = SendableBox(0)
        // 30 пингов по 5 с — 2,5 минуты без текста при живом сокете; между
        // пингами сторож делает несколько шагов.
        var pings: [Step] = []
        for _ in 0..<30 {
            pings.append(advance(time, by: 5))
            pings.append(.send(": ping\n\n"))
            pings.append(.run { mark.set(ticks.value) })
            pings.append(.waitUntil { ticks.value >= mark.value + 3 })
        }
        ScriptedSSEProtocol.register(host: host, responses: [
            [.send(chunk("Думаю")), .waitUntil { updates.value.last == "Думаю" }]
                + pings
                + [.waitUntil { statuses.value.contains { $0?.contains("keep-alive") == true } },
                   .send(chunk(" — готово.") + "data: [DONE]\n\n")],
        ])
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            silenceClock: virtualClock(time, ticks: ticks),
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [],
            session: session(),
            onSilence: { text in statuses.mutate { $0.append(text) } },
            onSilenceCard: { _ in cards.mutate { $0 += 1 } },
            onUpdate: { update in updates.mutate { $0.append(update.content) } })

        #expect(result.content == "Думаю — готово.")
        // Один запрос: молчание модели при живом сокете не переподключает.
        #expect(ScriptedSSEProtocol.requestCount(host: host) == 1)
        #expect(statuses.value.contains { $0?.contains("keep-alive") == true })
        // Всего 2,5 виртуальные минуты при пороге 10 — карточки быть не может.
        #expect(cards.value == 0)
        #expect(statuses.value.last == .some(nil))
    }

    @Test("Полная тишина без единого байта: статус и карточка, ход продолжается")
    func totalSilenceShowsStatusAndCardWithoutEndingTurn() async throws {
        let host = uniqueHost()
        defer { ScriptedSSEProtocol.finish(host: host) }
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let ticks = SendableBox(0)
        let statuses = SendableBox<[String?]>([])
        let cards = SendableBox(0)
        // Провайдер молчит 11 минут даже без заголовков, потом отвечает.
        ScriptedSSEProtocol.register(host: host, responses: [[
            advance(time, by: 11 * 60),
            .waitUntil { cards.value == 1 },
            .send(chunk("Ответ после тишины.") + "data: [DONE]\n\n"),
        ]])
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            silenceClock: virtualClock(time, ticks: ticks),
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [],
            session: session(),
            onSilence: { text in statuses.mutate { $0.append(text) } },
            onSilenceCard: { _ in cards.mutate { $0 += 1 } },
            onUpdate: { _ in })

        #expect(result.content == "Ответ после тишины.")
        #expect(ScriptedSSEProtocol.requestCount(host: host) == 1)
        #expect(cards.value == 1)
        let shown = statuses.value.compactMap { $0 }
        #expect(!shown.isEmpty)
        #expect(!shown.contains { $0.contains("keep-alive") })
        #expect(statuses.value.last == .some(nil))
    }

    @Test("Обрыв без [DONE] и более 30 минут недоступности API: статус, повторы на месте, ответ дописывается")
    func lostSocketReconnectsAndResumes() async throws {
        let host = uniqueHost()
        defer { ScriptedSSEProtocol.finish(host: host) }
        let updates = SendableBox<[String]>([])
        let notices = SendableBox<[String]>([])
        let console = SendableBox<[String]>([])
        let pauses = SendableBox<[TimeInterval]>([])
        let outage = Array(repeating: [Step.fail(.notConnectedToInternet)], count: 13)
        let failures = outage.count
        ScriptedSSEProtocol.register(host: host, responses: [
            [.send(chunk("Часть один. ")),
             .waitUntil { updates.value.last == "Часть один. " },
             .fail(.networkConnectionLost)],
        ] + outage + [
            [.send(chunk("Часть два.") + "data: [DONE]\n\n")],
        ])
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            retrySleep: { seconds in pauses.mutate { $0.append(seconds) } },
            quotaGate: nil, quotaProviders: [],
            session: session(),
            onNotice: { notice in notices.mutate { $0.append(notice) } },
            onConsole: { line in console.mutate { $0.append(line) } },
            onUpdate: { update in updates.mutate { $0.append(update.content) } })

        #expect(result.content == "Часть один. Часть два.")
        #expect(ScriptedSSEProtocol.requestCount(host: host) == failures + 2)
        // Каждый повтор после обрыва несёт полученную часть и просьбу продолжить,
        // а не начинает ответ заново.
        for index in 1...(failures + 1) {
            let body = try #require(ScriptedSSEProtocol.body(host: host, at: index))
            #expect(body.contains("Часть один."))
            #expect(body.contains(StreamContinuationLogic.continuationPrompt))
        }
        // Обрыв виден в статусе («…без [DONE] — переподключение…») и в консоли
        // с причиной; каждое неудачное подключение тоже дало строку статуса.
        #expect(notices.value.contains { $0.contains("[DONE]") })
        #expect(notices.value.count >= failures + 1)
        #expect(console.value.contains { $0.contains("URLError") })
        // Паузы идут по политике повторов: не больше 5 минут каждая.
        #expect(console.value.count == failures + 2)
        #expect(console.value.first?.contains("URLError") == true)
        #expect(console.value.last?.contains("[DONE]") == true)
        #expect(console.value.filter { $0.contains("URLError") }.count == failures + 1)
        #expect(pauses.value.reduce(0, +) >= 30 * 60)
        #expect(pauses.value.allSatisfy { $0 <= 5 })
        #expect(notices.value.count >= pauses.value.count)
        #expect(pauses.value.allSatisfy { $0 <= RequestRetryPolicy.maxDelaySeconds })
    }

    @Test("Ручное переподключение открытого сокета сохраняет уже показанный текст", arguments: [false, true])
    func manualReconnectBeforeOrAfterContent(hasPrefix: Bool) async throws {
        let host = uniqueHost()
        let connection = session()
        let release = SendableBox(false)
        defer {
            release.set(true)
            connection.invalidateAndCancel()
            ScriptedSSEProtocol.finish(host: host)
        }
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let ticks = SendableBox(0)
        let signal = StreamReconnectSignal()
        let updates = SendableBox<[String]>([])
        let notices = SendableBox<[String]>([])
        let retryPauses = SendableBox<[TimeInterval]>([])
        let prefix = "До. "
        var first: [Step] = []
        if hasPrefix {
            first = [.send(chunk(prefix)), .waitUntil { updates.value.contains(prefix) }]
        }
        // Первый запрос не заканчивается сам: обычный EOF не должен подменить кнопку.
        first += [.run { signal.request() }, .waitUntil { release.value }]
        ScriptedSSEProtocol.register(host: host, responses: [
            first, [.send(chunk("После.") + "data: [DONE]\n\n")],
        ])
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            silenceClock: virtualClock(time, ticks: ticks),
            reconnectSignal: signal, retrySleep: { delay in retryPauses.mutate { $0.append(delay) } },
            quotaGate: nil, quotaProviders: [], session: connection,
            onNotice: { notice in notices.mutate { $0.append(notice) } },
            onUpdate: { update in updates.mutate { $0.append(update.content) } })

        let expected = (hasPrefix ? prefix : "") + "После."
        #expect(result.content == expected)
        #expect(updates.value.last == expected)
        #expect(updates.value.contains(prefix) == hasPrefix)
        #expect(ScriptedSSEProtocol.requestCount(host: host) == 2)
        #expect(notices.value.count == 1)
        #expect(retryPauses.value.isEmpty)
        let secondBody = try #require(ScriptedSSEProtocol.body(host: host, at: 1))
        let object = try #require(JSONSerialization.jsonObject(with: Data(secondBody.utf8)) as? [String: Any])
        let actual = try #require(object["messages"] as? [[String: String]])
        var expectedMessages = [["role": "user", "content": "hi"]]
        if hasPrefix {
            expectedMessages += [
                ["role": "assistant", "content": prefix],
                ["role": "user", "content": StreamContinuationLogic.continuationPrompt],
            ]
        }
        #expect(actual == expectedMessages)
    }

    @Test("Обрыв при открытой карточке тишины: переподключение без решения по карточке")
    func cutWhileSilenceCardPendingReconnects() async throws {
        let host = uniqueHost()
        defer { ScriptedSSEProtocol.finish(host: host) }
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let ticks = SendableBox(0)
        let mark = SendableBox(0)
        let updates = SendableBox<[String]>([])
        let statuses = SendableBox<[String?]>([])
        let cards = SendableBox(0)
        let signal = StreamReconnectSignal()
        ScriptedSSEProtocol.register(host: host, responses: [
            [.send(chunk("До карточки. ")),
             .waitUntil { updates.value.last == "До карточки. " },
             advance(time, by: 11 * 60),
             .waitUntil { cards.value == 1 },
             // Пользователь карточку не трогает, а сокет обрывается.
             .fail(.networkConnectionLost)],
            // Новый поток живёт несколько шагов сторожа: устаревшее нажатие
            // «переподключить» не должно его порвать.
            [.send(chunk("После обрыва.")),
             .run { mark.set(ticks.value) },
             .waitUntil { ticks.value >= mark.value + 5 },
             .send("data: [DONE]\n\n")],
            [.send(chunk("Лишний запрос.") + "data: [DONE]\n\n")],
        ])
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            silenceClock: virtualClock(time, ticks: ticks),
            reconnectSignal: signal,
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [],
            session: session(),
            onNotice: { notice in
                // Нажатие по устаревшей карточке во время паузы переподключения.
                if notice.contains("[DONE]") { signal.request() }
            },
            onSilence: { text in statuses.mutate { $0.append(text) } },
            onSilenceCard: { _ in cards.mutate { $0 += 1 } },
            onUpdate: { update in updates.mutate { $0.append(update.content) } })

        #expect(result.content == "До карточки. После обрыва.")
        #expect(ScriptedSSEProtocol.requestCount(host: host) == 2)
        #expect(cards.value == 1)
        // После карточки статус сброшен (nil) — UI по нему убирает карточку.
        let recorded = statuses.value
        let firstShown = try #require(recorded.firstIndex { $0 != nil })
        #expect(recorded[firstShown...].contains { $0 == nil })
        #expect(recorded.last == .some(nil))
    }

    @Test("API 1.3: отмена до первого байта не выдаёт начало запроса за время получения данных")
    func cancelBeforeResponseHeaders() async throws {
        let host = uniqueHost()
        defer { ScriptedSSEProtocol.finish(host: host) }
        let lines = SendableBox<[String]>([])
        let started = SendableBox(false)
        let release = SendableBox(false)
        defer { release.set(true) }
        ScriptedSSEProtocol.register(host: host, responses: [[
            .run { started.set(true) }, .waitUntil { release.value },
        ]])
        let fakeSession = session()
        let task = Task {
            _ = try await DirectChatStreamer.stream(
                baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
                messages: [DirectChatMessage(role: "user", content: "hi")],
                quotaGate: nil, quotaProviders: [], session: fakeSession,
                onConsole: { line in lines.mutate { $0.append(line) } }, onUpdate: { _ in })
        }
        for _ in 0..<200 where !started.value {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(started.value)
        task.cancel()
        let result = await task.result
        if case .success = result { Issue.record("Ожидалась отмена") }
        #expect(lines.value == [L.t("Stream ended: %@ · no bytes received", L.t("Cancelled by user"))])
        #expect(ScriptedSSEProtocol.requestCount(host: host) == 1)
    }

    @Test("«Стоп» во время паузы переподключения прерывает ожидание")
    func stopDuringReconnectPause() async throws {
        let host = uniqueHost()
        defer { ScriptedSSEProtocol.finish(host: host) }
        let notices = SendableBox<[String]>([])
        let outcome = SendableBox<String>("running")
        // EOF без [DONE] — дальше пауза переподключения (~5 с настоящего сна).
        ScriptedSSEProtocol.register(host: host, responses: [[.send(chunk("Часть. "))]])
        let fakeSession = session()
        let task = Task {
            do {
                _ = try await DirectChatStreamer.stream(
                    baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
                    messages: [DirectChatMessage(role: "user", content: "hi")],
                    retrySleep: { seconds in
                        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    },
                    quotaGate: nil, quotaProviders: [],
                    session: fakeSession,
                    onNotice: { notice in notices.mutate { $0.append(notice) } },
                    onUpdate: { _ in })
                outcome.set("finished")
            } catch is CancellationError {
                outcome.set("cancelled")
            } catch {
                outcome.set("error: \(error)")
            }
        }
        var waited = 0
        while !notices.value.contains(where: { $0.contains("[DONE]") }), waited < 2_000 {
            try await Task.sleep(nanoseconds: 5_000_000)
            waited += 1
        }
        #expect(notices.value.contains { $0.contains("[DONE]") })
        task.cancel()
        await task.value
        #expect(outcome.value == "cancelled")
        #expect(ScriptedSSEProtocol.requestCount(host: host) == 1)
    }
    @Test("6.4: TurnEngine переживает паузу посреди write_file и пишет один раз")
    func stallAfterToolChunk() async throws {
        struct Gate: TurnApprovalGate {
            func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { .allow }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("aquarium.html")
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let host = uniqueHost()
        defer { ScriptedSSEProtocol.finish(host: host) }
        let events = SendableBox<[TurnEvent]>([])
        let early = SendableBox(false)
        let prefix = "```tool\n" + #"{"name":"write_file","args":{"path":"aquarium.html","content":"start"#
        let suffix = " finish\"}}\n```"
        let parts = try [prefix, suffix].map { part -> String in
            let payload = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": part]]]])
            return "data: " + String(decoding: payload, as: UTF8.self) + "\n\n"
        }
        ScriptedSSEProtocol.register(host: host, responses: [
            [.send(parts[0]), .waitUntil { events.value.contains(.text(prefix)) },
             advance(time, by: 11 * 60),
             .waitUntil { events.value.contains { if case .notice = $0 { return true }; return false } },
             .run { early.set(FileManager.default.fileExists(atPath: file.path)) },
             .send(parts[1]), .send("data: [DONE]\n\n")],
            [.send(chunk("OK")), .send("data: [DONE]\n\n")]
        ])
        let engine = TurnEngine(
            transport: DirectChatStreamTransport(
                baseURL: "http://\(host)/v1", apiKey: nil, session: session(),
                silenceClock: virtualClock(time, ticks: SendableBox(0))),
            executor: ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess),
            approvals: Gate())
        try await engine.run(TurnRequest(messages: [], model: "m"), maxIterations: 3) { event in
            events.mutate { $0.append(event) }
        }
        let recorded = events.value
        #expect(!early.value)
        #expect(recorded.contains { if case .console = $0 { return true }; return false })
        #expect(recorded.contains { if case .notice = $0 { return true }; return false })
        #expect(recorded.filter { if case .toolStarted = $0 { return true }; return false }.count == 1)
        #expect(try String(contentsOf: file, encoding: .utf8) == "start finish")
        #expect(ScriptedSSEProtocol.requestCount(host: host) == 2)
    }

}
