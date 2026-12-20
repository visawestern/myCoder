import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `InteractiveQuestionRouter`: `formatResult` (JSON сериализация
/// ответов, пусто, unicode) и `routeIfQuestion` — guard не-вопроса (nil),
/// невалидные аргументы (честная error-строка), и полный путь: карточка
/// регистрируется, ответ пользователя резолвится через `WebQuestionCenter`,
/// карточка скрывается, результат форматируется.
///
/// Выход ждём реальным резолвом (без сети): routeIfQuestion крутится в
/// Task'е, тест резолвит зарегистрированный request.
@Suite("InteractiveQuestionRouter — ask_user в циклах API-провайдеров", .serialized)
struct InteractiveQuestionRouterTests {

    @Test("formatResult: ответы → JSON, пусто, unicode")
    func formatResult() throws {
        let one = InteractiveQuestionRouter.formatResult([["kotlin"], ["swift"]])
        let parsed = try #require(JSONSerialization.jsonObject(with: Data(one.utf8)) as? [String: Any])
        #expect((parsed["answers"] as? [[String]]) == [["kotlin"], ["swift"]])

        let empty = InteractiveQuestionRouter.formatResult([])
        #expect(empty == #"{"answers":[]}"#)

        let unicode = InteractiveQuestionRouter.formatResult([["日本語"], ["café"]])
        let reparsed = try #require(
            JSONSerialization.jsonObject(with: Data(unicode.utf8)) as? [String: Any])
        #expect((reparsed["answers"] as? [[String]]) == [["日本語"], ["café"]])
    }

    @Test("routeIfQuestion: не-вопрос — nil (основной цикл продолжается)")
    func routeNonQuestion() async throws {
        let call = WebToolCall(name: "read_file", arguments: ["path": "App.swift"])
        var presented = 0
        let result = await InteractiveQuestionRouter.routeIfQuestion(
            call: call, center: WebQuestionCenter(), present: { _ in presented += 1 })
        #expect(result == nil)
        #expect(presented == 0, "карточка не показывается")
    }

    @Test("routeIfQuestion: ask_user без аргументов — честная error-строка")
    func routeInvalidArguments() async throws {
        let call = WebToolCall(name: "ask_user", arguments: [:])
        let result = await InteractiveQuestionRouter.routeIfQuestion(
            call: call, center: WebQuestionCenter(), present: { _ in })
        #expect(result?.contains("ask_user requires") == true)
    }

    @Test("ask_user карточка привязывается к текущему чату, а не к пустому sessionID")
    func questionIsBoundToCurrentSession() async throws {
        let call = WebToolCall(name: "ask_user", arguments: [
            "question": "Какой язык?",
            "options": #"["Swift","Kotlin"]"#
        ])
        let center = WebQuestionCenter()
        let (stream, continuation) = AsyncStream<PendingQuestionRequest?>.makeStream()
        let task = Task { @MainActor in
            await InteractiveQuestionRouter.routeIfQuestion(
                call: call,
                sessionID: "session-42",
                center: center,
                present: { continuation.yield($0) })
        }
        var iterator = stream.makeAsyncIterator()
        let presentationEvent = await iterator.next()
        let presented = try #require(presentationEvent)
        let pending = try #require(presented)
        #expect(pending.sessionID == "session-42")
        #expect(pending.withSessionID("other").sessionID == "session-42")
        #expect(PendingQuestionRequest(
            requestID: "q", sessionID: "", questions: pending.questions
        ).withSessionID("session-42").sessionID == "session-42")
        center.resolve(requestID: pending.requestID, answers: [["Swift"]])
        _ = await task.value
        continuation.finish()
    }

    @Test("routeIfQuestion: полный путь — регистрация, ответ, скрытие")
    func routeFullRoundTrip() async throws {
        let call = WebToolCall(name: "ask_user", arguments: [
            "question": "Какой язык?",
            "options": #"["Swift","Kotlin"]"#
        ])
        let center = WebQuestionCenter()
        let (stream, continuation) = AsyncStream<PendingQuestionRequest?>.makeStream()
        let task = Task { @MainActor in
            await InteractiveQuestionRouter.routeIfQuestion(
                call: call,
                center: center,
                present: { continuation.yield($0) })
        }
        var iterator = stream.makeAsyncIterator()
        let presentationEvent = await iterator.next()
        let presented = try #require(presentationEvent)
        let pending = try #require(presented)
        #expect(pending.questions.isEmpty == false)

        center.resolve(requestID: pending.requestID, answers: [["Swift"]])

        let result = await task.value
        #expect(result?.contains(#"["Swift"]"#) == true)
        let dismissalEvent = await iterator.next()
        let dismissed = try #require(dismissalEvent)
        #expect(dismissed == nil)
        continuation.finish()
    }
}