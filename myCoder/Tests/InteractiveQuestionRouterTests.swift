import Foundation
import Testing
@testable import myCoder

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
            call: call, present: { _ in presented += 1 })
        #expect(result == nil)
        #expect(presented == 0, "карточка не показывается")
    }

    @Test("routeIfQuestion: ask_user без аргументов — честная error-строка")
    func routeInvalidArguments() async throws {
        let call = WebToolCall(name: "ask_user", arguments: [:])
        let result = await InteractiveQuestionRouter.routeIfQuestion(
            call: call, present: { _ in })
        #expect(result?.contains("ask_user requires") == true)
    }

    @Test("ask_user карточка привязывается к текущему чату, а не к пустому sessionID")
    func questionIsBoundToCurrentSession() async throws {
        let call = WebToolCall(name: "ask_user", arguments: [
            "question": "Какой язык?",
            "options": #"["Swift","Kotlin"]"#
        ])
        var presentedRequests: [PendingQuestionRequest?] = []
        let task = Task {
            await InteractiveQuestionRouter.routeIfQuestion(
                call: call,
                sessionID: "session-42",
                present: { request in presentedRequests.append(request) })
        }
        for _ in 0..<1200 {
            if !presentedRequests.compactMap({ $0 }).isEmpty { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let pending = try #require(presentedRequests.compactMap({ $0 }).first)
        #expect(pending.sessionID == "session-42")
        #expect(pending.withSessionID("other").sessionID == "session-42")
        #expect(PendingQuestionRequest(
            requestID: "q", sessionID: "", questions: pending.questions
        ).withSessionID("session-42").sessionID == "session-42")
        WebQuestionCenter.shared.resolve(requestID: pending.requestID, answers: [["Swift"]])
        _ = try await task.value
    }

    @Test("routeIfQuestion: полный путь — регистрация, ответ, скрытие")
    func routeFullRoundTrip() async throws {
        let call = WebToolCall(name: "ask_user", arguments: [
            "question": "Какой язык?",
            "options": #"["Swift","Kotlin"]"#
        ])
        var presentedRequests: [PendingQuestionRequest?] = []
        let task = Task {
            await InteractiveQuestionRouter.routeIfQuestion(
                call: call,
                present: { request in presentedRequests.append(request) })
        }
        // Ждём регистрации: карточка показана.
        // Окно ожидания 60с: в полном прогоне MainActor перегружен GUI-рендером
        // (15с не хватило — проверено 2026-11-23). Wait остаётся ограниченным.
        for _ in 0..<1200 {
            if !presentedRequests.compactMap({ $0 }).isEmpty { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let pending = try #require(presentedRequests.compactMap({ $0 }).first)
        #expect(pending.questions.isEmpty == false)
        #expect(presentedRequests.count == 1)

        // Пользователь отвечает — центр резолвит ожидание.
        WebQuestionCenter.shared.resolve(
            requestID: pending.requestID, answers: [["Swift"]])

        let result = try await task.value
        #expect(result?.contains(#"["Swift"]"#) == true)
        // Карточка скрыта после ответа (второй present(nil)).
        #expect(presentedRequests.count == 2)
        if let last = presentedRequests.last {
            #expect(last == nil)
        }
    }
}