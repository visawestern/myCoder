import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
import MyCoderTestSupport

/// Книга улучшений, п. 5.1: ответ провайдера, который не разобрался, больше
/// не исчезает молча — в логе видно, что пришло. Строки ловятся task-local
/// `AppLog.failureSink`, без сети и без файла лога.
@Suite("Транспорты: ошибки разбора ответа видны в логе (книга, п. 5.1)")
struct TransportErrorVisibilityTests {

    @Test("HTML-страница шлюза вместо JSON: nil, как раньше, а начало тела в логе")
    func htmlBodyIsLogged() {
        let body = Data("<html><body>502 Bad Gateway</body></html>".utf8)
        let lines = SendableBox<[String]>([])
        let result = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            DirectChatClient.parseResponse(body)
        }
        #expect(result == nil)
        #expect(lines.value.count == 1)
        #expect(lines.value.first?.contains("502 Bad Gateway") == true)
    }

    @Test("Нормальный ответ разбирается без строк в логе")
    func validBodyLogsNothing() {
        let body = Data(#"{"choices":[{"message":{"content":"hi"},"finish_reason":"stop"}]}"#.utf8)
        let lines = SendableBox<[String]>([])
        let result = AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            DirectChatClient.parseResponse(body)
        }
        #expect(result?.content == "hi")
        #expect(lines.value.isEmpty)
    }

    @Test("Пустой data-кадр serve-потока — не ошибка, битый — в логе")
    func serveEventFrames() {
        let lines = SendableBox<[String]>([])
        AppLog.$failureSink.withValue({ line in lines.mutate { $0.append(line) } }) {
            #expect(OpenCodeServeClient.parseStreamEvent("data:") == nil)
            #expect(lines.value.isEmpty)
            #expect(OpenCodeServeClient.parseStreamEvent("data: {not json") == nil)
        }
        #expect(lines.value.count == 1)
        #expect(lines.value.first?.contains("{not json") == true)
    }
}
