import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие WebRemoteChatIdentityLogic: валидация кандидатов, извлечение из
/// URL, каноничные URL.
@MainActor
@Suite("WebRemoteChatIdentityLogic — валидация и URL")
struct WebRemoteChatIdentityLogicTests {

    @Test("firstValid: принимает id-подобные значения")
    func firstValidAccepts() {
        #expect(WebRemoteChatIdentityLogic.firstValid(["abc123"]) == "abc123")
        #expect(WebRemoteChatIdentityLogic.firstValid(["  abcd  "]) == "abcd")
        #expect(WebRemoteChatIdentityLogic.firstValid(["ses_abc"]) == "ses_abc")
    }

    @Test("firstValid: отклоняет заглушки/плохие значения")
    func firstValidRejects() {
        #expect(WebRemoteChatIdentityLogic.firstValid(["chat", "history", "new", "settings", "login", "profile", "pricing", "premium", "undefined", "null", "none", "search"]) == nil)
        #expect(WebRemoteChatIdentityLogic.firstValid(["abc"]) == nil, "короче 4")
        #expect(WebRemoteChatIdentityLogic.firstValid(["1234"]) == nil, "только цифры")
        #expect(WebRemoteChatIdentityLogic.firstValid(["ab/cd"]) == nil)
        #expect(WebRemoteChatIdentityLogic.firstValid(["ab?cd"]) == nil)
        #expect(WebRemoteChatIdentityLogic.firstValid(["ab#cd"]) == nil)
        #expect(WebRemoteChatIdentityLogic.firstValid(["a=b"]) == nil)
        #expect(WebRemoteChatIdentityLogic.firstValid(["a&b"]) == nil)
        #expect(WebRemoteChatIdentityLogic.firstValid(["a%b"]) == nil)
        #expect(WebRemoteChatIdentityLogic.firstValid(["ab:cd"]) == nil)
        #expect(WebRemoteChatIdentityLogic.firstValid([""]) == nil)
        #expect(WebRemoteChatIdentityLogic.firstValid(["  "]) == nil)
        #expect(WebRemoteChatIdentityLogic.firstValid([]) == nil)
    }

    @Test("firstValid: дедупликация, первый валидный")
    func firstValidDeduplicates() {
        #expect(WebRemoteChatIdentityLogic.firstValid(["bad/", "good1", "good1", "good2"]) == "good1")
    }

    @Test("chatIDFromURL: /chat/{id} и /c/{id}")
    func chatIDFromURLCases() {
        #expect(WebRemoteChatIdentityLogic.chatIDFromURL("https://kimi.com/chat/abc123") == "abc123")
        #expect(WebRemoteChatIdentityLogic.chatIDFromURL("https://chatgpt.com/c/xyz789?x=1") == "xyz789")
        #expect(WebRemoteChatIdentityLogic.chatIDFromURL("https://example.com/chat/abc123#top") == "abc123")
        #expect(WebRemoteChatIdentityLogic.chatIDFromURL("https://example.com/chat/history") == nil)
        #expect(WebRemoteChatIdentityLogic.chatIDFromURL("https://example.com/") == nil)
        #expect(WebRemoteChatIdentityLogic.chatIDFromURL("") == nil)
    }

    @Test("canonicalURL: формирует URL, отклоняет невалидное")
    func canonicalURLCases() {
        let url = WebRemoteChatIdentityLogic.canonicalURL(
            baseURL: "https://kimi.com", vendor: .kimi, chatID: "abc123")
        #expect(url == "https://kimi.com/chat/abc123")
        let gpt = WebRemoteChatIdentityLogic.canonicalURL(
            baseURL: "https://chatgpt.com/", vendor: .chatgpt, chatID: "xyz789")
        #expect(gpt == "https://chatgpt.com/c/xyz789")
        #expect(WebRemoteChatIdentityLogic.canonicalURL(
            baseURL: "https://kimi.com", vendor: .kimi, chatID: "history") == nil)
        #expect(WebRemoteChatIdentityLogic.canonicalURL(
            baseURL: "", vendor: .kimi, chatID: "abc123") == nil)
    }
}
