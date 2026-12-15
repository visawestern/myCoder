import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("WebChatEchoLogic")
struct WebChatEchoLogicTests {
    @Test("isEcho: точное совпадение → true")
    func exact() {
        #expect(WebChatEchoLogic.isEcho("Hello world", of: "hello   world"))
    }

    @Test("isEcho: разный текст → false")
    func different() {
        #expect(!WebChatEchoLogic.isEcho("answer", of: "prompt"))
    }

    @Test("isEcho: слишком короткие → false")
    func short() {
        #expect(!WebChatEchoLogic.isEcho("ab", of: "ab"))
        #expect(!WebChatEchoLogic.isEcho("abcd", of: "abc"))
    }

    @Test("isEcho: подстрока не считается echo")
    func substring() {
        #expect(!WebChatEchoLogic.isEcho("TEST-OK", of: "prompt contains TEST-OK here"))
    }

    @Test("isEcho: пустые → false")
    func empty() {
        #expect(!WebChatEchoLogic.isEcho("", of: ""))
    }

    @Test("isEcho: регистр игнорируется")
    func caseInsensitive() {
        #expect(WebChatEchoLogic.isEcho("HELLO", of: "hello"))
    }
}
