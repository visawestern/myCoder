import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие OpenCodeServeClient: URL, тело, парсинг, store и ошибки.
@MainActor
@Suite("OpenCodeServeClient — URL/парсинг/store")
struct OpenCodeServeClientTests {

    @Test("sessionURL: нормализация слэша")
    func sessionURLCases() {
        #expect(OpenCodeServeClient.sessionURL(baseURL: "http://127.0.0.1:4096") == "http://127.0.0.1:4096/session")
        #expect(OpenCodeServeClient.sessionURL(baseURL: "http://127.0.0.1:4096/") == "http://127.0.0.1:4096/session")
    }

    @Test("messageURL: с sessionID")
    func messageURLCases() {
        #expect(OpenCodeServeClient.messageURL(baseURL: "http://h:4096", sessionID: "s1") == "http://h:4096/session/s1/message")
        #expect(OpenCodeServeClient.messageURL(baseURL: "http://h:4096/", sessionID: "s1") == "http://h:4096/session/s1/message")
    }

    @Test("messageBody: словарь с model и parts")
    func messageBodyCases() {
        let body = OpenCodeServeClient.messageBody(modelID: "model-x", text: "hi", providerID: "oc")
        let model = body["model"] as? [String: String]
        #expect(model?["providerID"] == "oc")
        #expect(model?["modelID"] == "model-x")
        let parts = body["parts"] as? [[String: String]]
        #expect(parts?.first?["type"] == "text")
        #expect(parts?.first?["text"] == "hi")
    }

    @Test("extractSessionID: id из JSON")
    func extractSessionIDCases() {
        #expect(OpenCodeServeClient.extractSessionID(from: Data(#"{"id":"ses_1"}"#.utf8)) == "ses_1")
        #expect(OpenCodeServeClient.extractSessionID(from: Data(#"{"other":1}"#.utf8)) == nil)
        #expect(OpenCodeServeClient.extractSessionID(from: Data("not json".utf8)) == nil)
        #expect(OpenCodeServeClient.extractSessionID(from: Data(#"{"id":""}"#.utf8)) == nil)
    }

    @Test("extractText: склеивает text-части")
    func extractTextCases() {
        let json = #"{"parts":[{"type":"text","text":"Hello"},{"type":"tool"},{"type":"text","text":" world"}]}"#
        #expect(OpenCodeServeClient.extractText(from: Data(json.utf8)) == "Hello world")
        #expect(OpenCodeServeClient.extractText(from: Data(#"{"parts":[{"type":"tool"}]}"#.utf8)) == nil)
        #expect(OpenCodeServeClient.extractText(from: Data(#"{"other":1}"#.utf8)) == nil)
        #expect(OpenCodeServeClient.extractText(from: Data("bad".utf8)) == nil)
    }

    @Test("OpenCodeServeSessionStore: remember/sessionID/forget")
    func storeCases() {
        let store = OpenCodeServeSessionStore()
        #expect(store.sessionID(for: "chat1") == nil)
        store.remember(sessionID: "ses_x", for: "chat1")
        #expect(store.sessionID(for: "chat1") == "ses_x")
        store.forget(chatID: "chat1")
        #expect(store.sessionID(for: "chat1") == nil)
    }

    @Test("OpenCodeServeError: описания")
    func errorDescriptions() {
        #expect(OpenCodeServeError.transport("x").errorDescription?.contains("OpenCode") == true)
        #expect(OpenCodeServeError.unauthorized.errorDescription?.contains("401") == true)
        #expect(OpenCodeServeError.http(status: 500, body: "boom").errorDescription == "Local OpenCode server returned HTTP 500 — boom")
        #expect(OpenCodeServeError.http(status: 500, body: "").errorDescription == "Local OpenCode server returned HTTP 500")
        #expect(OpenCodeServeError.decode.errorDescription?.contains("parse") == true)
        #expect(OpenCodeServeError.emptyResponse.errorDescription != nil)
    }
}
