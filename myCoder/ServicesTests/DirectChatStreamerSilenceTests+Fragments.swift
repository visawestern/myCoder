import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderServices

extension DirectChatStreamerSilenceTests {
    @Test("Медленные байты незавершённой строки SSE не означают тишину или keep-alive")
    func fragmentsBeforeLineEnding() async throws {
        let host = uniqueHost()
        defer { ScriptedSSEProtocol.finish(host: host) }
        let session = session()
        defer { session.invalidateAndCancel() }
        let task = SendableBox<URLSessionTask?>(nil)
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let ticks = SendableBox(0), mark = SendableBox(0), cards = SendableBox(0)
        let statuses = SendableBox<[String?]>([]), updates = SendableBox<[String]>([])
        let visibleBeforeNewline = SendableBox<[String]>([])
        let start = chunk("A"), end = "Б😀"
        var steps: [Step] = [.send(start), .waitUntil { updates.value.last == "A" },
                             .run { session.getAllTasks { task.set($0.first) } },
                             .waitUntil { task.value != nil }]
        // Дробим настоящий UTF-8, в том числе внутри emoji. Переходим к
        // следующему такту, только когда URLSession подтвердил получение байта.
        var total = Int64(start.utf8.count)
        for byte in chunk(end).dropLast(2).utf8 {
            total += 1
            let expected = total
            steps += [.sendBytes(Data([byte])),
                      .waitUntil { (task.value?.countOfBytesReceived ?? -1) >= expected },
                      .run { mark.set(ticks.value); time.mutate { $0.addTimeInterval(5) } },
                      .waitUntil { ticks.value >= mark.value + 2 }]
        }
        steps += [.run { visibleBeforeNewline.set(updates.value) },
                  .send("\r\n\r\ndata: [DONE]\r\n\r\n")]
        ScriptedSSEProtocol.register(host: host, responses: [steps])
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")], updateInterval: 0,
            silenceMinutes: 1, silenceClock: virtualClock(time, ticks: ticks),
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [], session: session,
            onSilence: { text in statuses.mutate { $0.append(text) } },
            onSilenceCard: { _ in cards.mutate { $0 += 1 } },
            onUpdate: { update in updates.mutate { $0.append(update.content) } })
        #expect(visibleBeforeNewline.value == ["A"])
        #expect(statuses.value.compactMap { $0 }.isEmpty)
        #expect(cards.value == 0)
        #expect(result.content == "A" + end)
        #expect(ScriptedSSEProtocol.requestCount(host: host) == 1)
    }

    @Test("После последнего фрагмента настоящая тишина всё же вызывает карточку")
    func stoppedFragmentStillPrompts() async throws {
        let host = uniqueHost()
        defer { ScriptedSSEProtocol.finish(host: host) }
        let session = session()
        defer { session.invalidateAndCancel() }
        let task = SendableBox<URLSessionTask?>(nil)
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let ticks = SendableBox(0), mark = SendableBox(0), cards = SendableBox(0)
        let updates = SendableBox<[String]>([]), statuses = SendableBox<[String?]>([])
        let start = chunk("A"), prefix = "data: "
        let target = Int64(start.utf8.count + prefix.utf8.count)
        let steps: [Step] = [
            .send(start), .waitUntil { updates.value == ["A"] },
            .run { session.getAllTasks { task.set($0.first) } },
            .waitUntil { task.value != nil }, .send(prefix),
            .waitUntil { (task.value?.countOfBytesReceived ?? -1) >= target },
            .run { mark.set(ticks.value) }, .waitUntil { ticks.value >= mark.value + 2 },
            .run { time.mutate { $0.addTimeInterval(65) } },
            .waitUntil { cards.value == 1 },
            .send(String(chunk("B").dropFirst(prefix.count)) + "data: [DONE]\n\n")
        ]
        ScriptedSSEProtocol.register(host: host, responses: [steps])
        let result = try await DirectChatStreamer.stream(
            baseURL: "http://\(host)/v1", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")], updateInterval: 0,
            silenceMinutes: 1, silenceClock: virtualClock(time, ticks: ticks),
            retrySleep: { _ in }, quotaGate: nil, quotaProviders: [], session: session,
            onSilence: { text in statuses.mutate { $0.append(text) } },
            onSilenceCard: { _ in cards.mutate { $0 += 1 } },
            onUpdate: { update in updates.mutate { $0.append(update.content) } })
        let shown = statuses.value.compactMap { $0 }
        #expect(!shown.isEmpty)
        #expect(!shown.contains { $0.contains("keep-alive") })
        #expect(statuses.value.last == .some(nil))
        #expect(cards.value == 1)
        #expect(result.content == "AB")
        #expect(ScriptedSSEProtocol.requestCount(host: host) == 1)
    }
}
