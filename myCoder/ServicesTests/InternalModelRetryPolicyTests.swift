import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 1.2: ошибки провайдера у внутренней модели повторяются
/// бесконечно с паузой до 5 минут, а непригодный ответ переспрашивается
/// ограниченное число раз и честно завершается nil.
@Suite("Повторы внутренней модели (книга, п. 1.2)")
struct InternalModelRetryPolicyTests {

    @Test("Ошибки провайдера не прекращают повторы: успех после 20 ответов 503")
    func providerErrorsRetryUntilSuccess() async {
        let counter = Counter()
        let text = await InternalModelRunner.retrying(
            sleep: { _ in },
            operation: {
                let n = await counter.next()
                if n <= 20 { throw DirectChatError.http(status: 503, body: "overloaded") }
                return "ok"
            },
            accept: { $0 == "ok" })
        #expect(text == "ok")
        #expect(await counter.value == 21)
    }

    @Test("Паузы растут и не превышают 300 секунд")
    func delaysGrowAndCap() async {
        let delays = DelayLog()
        let counter = Counter()
        _ = await InternalModelRunner.retrying(
            sleep: { delay in await delays.append(delay) },
            operation: {
                let n = await counter.next()
                if n <= 12 { throw DirectChatError.transport("offline") }
                return "ok"
            },
            accept: { !$0.isEmpty })
        let recorded = await delays.values
        #expect(recorded.count == 12)
        for (index, delay) in recorded.enumerated() {
            let expected = min(5 * pow(2, Double(index)), 300)
            #expect(delay <= 300)
            #expect(delay >= expected * 0.9 - 0.001)
            #expect(delay <= expected * 1.1 + 0.001)
        }
        #expect(recorded.last == 300 || recorded.last! > 250)
    }

    @Test("Непригодные ответы: ровно N подряд, потом честный nil")
    func unusableAnswersStopAfterLimit() async {
        let counter = Counter()
        let text = await InternalModelRunner.retrying(
            maxAttempts: 3,
            sleep: { _ in },
            operation: {
                _ = await counter.next()
                return "не то"
            },
            accept: { _ in false })
        #expect(text == nil)
        #expect(await counter.value == 3)
    }

    @Test("После ошибки провайдера цикл продолжается и принимает следующий пригодный ответ")
    func providerErrorThenSuccess() async {
        let counter = Counter()
        let text = await InternalModelRunner.retrying(
            maxAttempts: 5,
            sleep: { _ in },
            operation: {
                let n = await counter.next()
                if n == 1 { throw DirectChatError.http(status: 503, body: "x") }
                return n == 2 ? "не то" : "ok"
            },
            accept: { $0 == "ok" })
        #expect(text == "ok")
        #expect(await counter.value == 3)
    }

    @Test("Нет внутренней модели — без бесконечных повторов")
    func noModelStopsImmediately() async {
        let counter = Counter()
        let text = await InternalModelRunner.retrying(
            sleep: { _ in },
            operation: {
                _ = await counter.next()
                throw InternalModelRunner.NoModelError()
            },
            accept: { !$0.isEmpty })
        #expect(text == nil)
        #expect(await counter.value == 1)
    }

    @Test("Отмена прекращает повторы")
    func cancellationStops() async {
        let counter = Counter()
        let task = Task {
            await InternalModelRunner.retrying(
                sleep: { _ in },
                operation: {
                    _ = await counter.next()
                    throw DirectChatError.transport("offline")
                },
                accept: { !$0.isEmpty })
        }
        task.cancel()
        _ = await task.value
        #expect(await counter.value <= 1)
    }
}

private actor Counter {
    private(set) var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}

private actor DelayLog {
    private(set) var values: [TimeInterval] = []
    func append(_ value: TimeInterval) { values.append(value) }
}
