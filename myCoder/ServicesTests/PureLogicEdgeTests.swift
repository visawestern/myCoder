import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви чистых логических файлов (MCPConfigMutationLogic,
/// NetworkInterceptor+RequestBuilder). Без сети/AppKit — детерминированные
/// табличные проверки, каждая закрывает конкретную line-ветвь покрытия.
@Suite("Чистая логика — граничные ветви")
struct PureLogicEdgeTests {

    // MARK: - MCPConfigMutationLogic

    @Test("MCPConfigMutationError: все описания")
    func mcpErrorDescriptions() {
        #expect(MCPConfigMutationError.invalidJSON.errorDescription?.contains("valid JSON") == true)
        #expect(MCPConfigMutationError.missingServersObject.errorDescription?.contains("mcpServers") == true)
        #expect(MCPConfigMutationError.targetMissing("x").errorDescription?.contains("x") == true)
        #expect(MCPConfigMutationError.encodingFailed.errorDescription?.contains("encoded") == true)
    }

    @Test("MCP: remove отсутствующего id — targetMissing")
    func mcpRemoveMissing() {
        let src = Data(#"{"mcpServers":{"alpha":{}}}"#.utf8)
        #expect(throws: MCPConfigMutationError.self) {
            try MCPConfigMutationLogic.remove(data: src, id: "nope")
        }
    }

    @Test("MCP: нет mcpServers — missingServersObject")
    func mcpMissingServers() {
        let src = Data(#"{"other":{}}"#.utf8)
        #expect(throws: MCPConfigMutationError.missingServersObject) {
            try MCPConfigMutationLogic.setDisabled(data: src, id: "x", disabled: true)
        }
        #expect(throws: MCPConfigMutationError.missingServersObject) {
            try MCPConfigMutationLogic.remove(data: src, id: "x")
        }
    }

    @Test("MCP: битый JSON — invalidJSON")
    func mcpInvalidJSON() {
        #expect(throws: MCPConfigMutationError.invalidJSON) {
            try MCPConfigMutationLogic.setDisabled(data: Data("not json".utf8), id: "x", disabled: true)
        }
    }

    @Test("MCP: setDisabled на не-объект — targetMissing")
    func mcpNonObjectEntry() {
        let src = Data(#"{"mcpServers":{"alpha":"not-object"}}"#.utf8)
        #expect(throws: MCPConfigMutationError.targetMissing("alpha")) {
            try MCPConfigMutationLogic.setDisabled(data: src, id: "alpha", disabled: true)
        }
    }

    // MARK: - NetworkInterceptor+RequestBuilder

    private func endpoint(url: String, body: String = #"{"message":"{{message}}"}"#) -> ChatAPIEndpoint {
        ChatAPIEndpoint(url: url, method: "POST", headers: [:], bodyTemplate: body,
                        isStreaming: false, contentType: "application/json",
                        authLocation: nil, authToken: nil)
    }

    @Test("RequestBuilder: невалидный URL → about:blank, без таймаута")
    func requestInvalidURL() {
        let req = NetworkInterceptor.buildDirectRequest(
            endpoint: endpoint(url: "://bad url"), cookies: [], message: "x")
        #expect(req.url?.absoluteString == "about:blank")
        #expect(req.timeoutInterval == ChatNetworkTimeouts.noTimeout)
    }

    @Test("RequestBuilder: ConnectRPC (kimi.gateway.chat) — connect+json заголовки и тело")
    func requestConnectRPC() {
        let ep = endpoint(url: "https://kimi.gateway.chat/v1/chat")
        let req = NetworkInterceptor.buildDirectRequest(endpoint: ep, cookies: [], message: "Hello")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/connect+json")
        #expect(req.value(forHTTPHeaderField: "Accept") == "application/connect+json")
        let body = String(data: req.httpBody ?? Data(), encoding: .utf8) ?? ""
        #expect(body.contains("Hello"))
        #expect(body.contains("kimi"))
    }

    @Test("RequestBuilder: ChatService URL тоже считается ConnectRPC")
    func requestChatServiceConnectRPC() {
        let ep = endpoint(url: "https://example.test/ChatService/Send")
        let req = NetworkInterceptor.buildDirectRequest(endpoint: ep, cookies: [], message: "M")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/connect+json")
    }

    @Test("RequestBuilder: cookie и Bearer-token заголовки")
    func requestCookieAndAuth() {
        let ep = ChatAPIEndpoint(url: "https://api.example.test/chat", method: "POST", headers: [:],
                                 bodyTemplate: #"{"message":"{{message}}"}"#, isStreaming: false,
                                 contentType: "application/json", authLocation: "Authorization",
                                 authToken: "tok")
        let cookie = BrowserCookie(name: "sid", value: "42", domain: "example.test", path: "/")
        let req = NetworkInterceptor.buildDirectRequest(endpoint: ep, cookies: [cookie], message: "hi")
        #expect(req.value(forHTTPHeaderField: "Cookie") == "sid=42")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test("buildBodyTemplate: nil → дефолтный шаблон")
    func bodyTemplateNil() {
        #expect(NetworkInterceptor.buildBodyTemplate(body: nil) == "{\"message\": \"{{message}}\"}")
    }

    @Test("buildBodyTemplate: JSON-поле message заменяется на плейсхолдер")
    func bodyTemplateJSONField() {
        let out = NetworkInterceptor.buildBodyTemplate(body: #"{"message":"old","keep":1}"#)
        #expect(out.contains("{{message}}"))
        #expect(out.contains("keep"))
        #expect(!out.contains("old"))
    }

    @Test("buildBodyTemplate: не-JSON — regex-fallback по message")
    func bodyTemplateRegexFallback() {
        let out = NetworkInterceptor.buildBodyTemplate(body: #"{"message":"old value"}"#)
        #expect(out.contains("{{message}}"))
    }
}
