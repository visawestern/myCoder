import Foundation
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Покрытие MyCoderAPIServer+Actions (jsonResponse/notFound) и
/// ChatScrollBridge+API.scroll(toAnchor:) (без активного окна).
@MainActor
@Suite("API ответы + scroll anchor")
struct APIResponsesTests {

    @Test("jsonResponse: HTTP 200 + JSON-тело")
    func jsonResponseFormats() {
        let server = MyCoderAPIServer()
        let out = server.jsonResponse(["ok": true])
        #expect(out.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(out.contains("Content-Type: application/json"))
        #expect(out.contains("\"ok\" : true") || out.contains("\"ok\": true"))
        #expect(out.contains("Content-Length: "))
    }

    @Test("notFound: HTTP 404")
    func notFoundFormats() {
        let server = MyCoderAPIServer()
        let out = server.notFound()
        #expect(out.hasPrefix("HTTP/1.1 404 Not Found"))
        #expect(out.contains("not found"))
    }

    @Test("scroll(toAnchor:): без регистрации → ошибка")
    func scrollAnchorUnregistered() {
        let bridge = ChatScrollBridge.shared
        let result = bridge.scroll(toAnchor: "m1")
        #expect(result["ok"] as? Bool == false)
        #expect(result["error"] != nil)
    }

    @Test("scroll(toAnchor:): с регистрацией → ok")
    func scrollAnchorRegistered() {
        let bridge = ChatScrollBridge.shared
        var jumped: (String, UnitPoint)?
        bridge.registerAnchorJumper { id, anchor in jumped = (id, anchor) }
        let result = bridge.scroll(toAnchor: "m1", anchor: .bottom)
        #expect(result["ok"] as? Bool == true)
        #expect(result["anchor"] as? String == "m1")
        #expect(jumped?.0 == "m1")
        #expect(jumped?.1 == .bottom)
        #expect(result["before"] != nil)
        bridge.clearAnchorJumper()
        #expect(bridge.scroll(toAnchor: "x")["ok"] as? Bool == false)
    }
}
