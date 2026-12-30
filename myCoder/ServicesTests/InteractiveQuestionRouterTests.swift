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

    @MainActor
    @Test("Captured old phase cannot register over a successor's actual mailbox")
    func oldCapturedOwnerCannotReplaceSuccessor() async throws {
        let call = WebToolCall(name: "ask_user", arguments: [
            "question": "Fixture?", "options": #"["Yes","No"]"#
        ])
        let center = WebQuestionCenter()
        let phases = TurnPhaseCenter()
        let old = phases.begin(sessionID: "same-chat", assistantID: "same-row")
        let successor = phases.begin(sessionID: "same-chat", assistantID: "same-row")
        let pending = PendingQuestionRequest(requestID: "successor-question", sessionID: "same-chat",
                                              questions: PlanQuestionLogic.questions(fromArguments: call.arguments),
                                              replyOrigin: .capturedLocal)
        try #require(center.registerCapturedIfFree(pending))
        var presentations = 0
        var dismissals = 0
        let result = await InteractiveQuestionRouter.routeCapturedQuestion(call: call, sessionID: "same-chat",
            center: center, isCurrent: { phases.isActive(old) }, present: { _ in
                presentations += 1
                return true
            }, dismiss: { _ in dismissals += 1 })
        #expect(result?.disposition == .cancelled)
        #expect(presentations == 0 && dismissals == 0)
        #expect(center.current == pending && phases.isActive(successor))
        #expect(center.resolveCaptured(pending, answers: [["Yes"]]))
        #expect(await center.awaitAnswer(requestID: pending.requestID, timeoutSeconds: 0) == [["Yes"]])
        #expect(center.finishCaptured(requestID: pending.requestID))
    }

    @MainActor
    @Test("Captured question replacement while waiting cannot dismiss or consume successor")
    func capturedQuestionReplacementRevokesOldWaiter() async throws {
        let call = WebToolCall(name: "ask_user", arguments: [
            "question": "Fixture?", "options": #"["Yes","No"]"#
        ])
        let center = WebQuestionCenter()
        let phases = TurnPhaseCenter()
        let old = phases.begin(sessionID: "same-chat", assistantID: "same-row")
        let (stream, signal) = AsyncStream<PendingQuestionRequest>.makeStream()
        var dismissals: [String] = []
        let task = Task { @MainActor in
            await InteractiveQuestionRouter.routeCapturedQuestion(call: call, sessionID: "same-chat",
                center: center, isCurrent: { phases.isActive(old) },
                present: { request in
                    signal.yield(request)
                    return true
                },
                dismiss: { dismissals.append($0) })
        }
        var events = stream.makeAsyncIterator()
        let event = await events.next()
        let first = try #require(event)
        #expect(center.current == first)
        let successor = phases.begin(sessionID: "same-chat", assistantID: "same-row")
        let pending = PendingQuestionRequest(requestID: "new-question", sessionID: "same-chat", questions: first.questions)
        // Existing legacy registration is deliberately not rewritten. It can replace
        // the old slot; the captured router must lose its lease and refuse stale output.
        center.register(pending)
        let result = await task.value
        #expect(result?.disposition == .cancelled && dismissals.isEmpty)
        #expect(center.current == pending && phases.isActive(successor))
        center.resolve(requestID: pending.requestID, answers: [["No"]])
        #expect(await center.awaitAnswer(requestID: pending.requestID, timeoutSeconds: 0) == [["No"]])
        signal.finish()
    }

    @MainActor
    @Test("Current captured question returns the exact immediate answer and releases only its lease")
    func capturedQuestionRoundTrip() async throws {
        let call = WebToolCall(name: "ask_user", arguments: [
            "question": "Fixture?", "options": #"["Yes","No"]"#
        ])
        let center = WebQuestionCenter()
        var shown: String?
        var dismissed: String?
        let result = await InteractiveQuestionRouter.routeCapturedQuestion(call: call, sessionID: "fixture",
            center: center, isCurrent: { true }, present: { pending in
                shown = pending.requestID
                #expect(center.resolveCaptured(pending, answers: [["Yes"]]))
                return true
            }, dismiss: { dismissed = $0 })
        #expect(result?.disposition == .observed && result?.text == #"{"answers":[["Yes"]]}"#)
        #expect(shown != nil && shown == dismissed && center.current == nil)
        let next = PendingQuestionRequest(requestID: "next", sessionID: "fixture",
            questions: PlanQuestionLogic.questions(fromArguments: call.arguments), replyOrigin: .capturedLocal)
        #expect(center.registerCapturedIfFree(next))
        #expect(center.finishCaptured(requestID: next.requestID))
    }

    @Test("Captured answer needs the original card and cannot borrow a replaced mailbox")
    func capturedAnswerRequiresExactCard() async throws {
        let center = WebQuestionCenter()
        let old = PendingQuestionRequest(requestID: "old", sessionID: "fixture",
                                         questions: [], replyOrigin: .capturedLocal)
        let next = PendingQuestionRequest(requestID: "next", sessionID: "fixture",
                                          questions: [], replyOrigin: .capturedLocal)
        #expect(next.answerRoute(expectedRequestID: old.requestID) == .stale)
        #expect(next.answerRoute(expectedRequestID: nil) == .stale)
        #expect(next.answerRoute(expectedRequestID: next.requestID) == .capturedLocal)
        try #require(center.registerCapturedIfFree(old))
        try #require(center.finishCaptured(requestID: old.requestID))
        try #require(center.registerCapturedIfFree(next))
        #expect(!center.resolveCaptured(old, answers: [["wrong"]]))
        center.resolve(requestID: next.requestID, answers: [["unscoped"]])
        #expect(center.current == next && center.answer(for: next.requestID) == nil)
        #expect(center.resolveCaptured(next, answers: [["right"]]))
        #expect(await center.awaitAnswer(requestID: next.requestID, timeoutSeconds: 0) == [["right"]])
        #expect(center.finishCaptured(requestID: next.requestID))
    }

    @Test("Retained captured card never retargets a same-ID noncaptured question")
    func staleCapturedCardCannotResolveLegacyReplacement() throws {
        let center = WebQuestionCenter()
        let old = PendingQuestionRequest(requestID: "same", sessionID: "fixture",
                                         questions: [], replyOrigin: .capturedLocal)
        let replacement = PendingQuestionRequest(requestID: "same", sessionID: "fixture", questions: [])
        try #require(center.registerCapturedIfFree(old))
        center.register(replacement)
        #expect(!center.resolveCaptured(old, answers: [["wrong"]]))
        #expect(center.current == replacement && center.answer(for: replacement.requestID) == nil)
        center.resolve(requestID: replacement.requestID, answers: [["right"]])
        #expect(center.answer(for: replacement.requestID) == [["right"]])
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