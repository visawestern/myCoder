import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@MainActor
@Suite("WEB-CHAT-12: approval interruption in web agent loop")
struct WebChatApprovalInterruptionTests {
    final class ApprovalBridge: BrowserAutomationBridge, @unchecked Sendable {
        var typed: [String] = []
        var submitted = false
        var firstText = ""
        var lastText = ""

        func navigate(to url: String) async throws {}
        func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws { typed.append(text) }
        func click(selector: String) async throws { submitted = true }
        func readText(selector: String) async throws -> String {
            if submitted {
                return "```tool\n{\"name\":\"write_file\",\"args\":{\"path\":\"a.txt\",\"content\":\"x\"}}\n```"
            }
            return firstText
        }
        func readTextLast(selector: String) async throws -> String {
            if submitted {
                return "```tool\n{\"name\":\"write_file\",\"args\":{\"path\":\"a.txt\",\"content\":\"x\"}}\n```"
            }
            return lastText.isEmpty ? firstText : lastText
        }
        func responseFingerprint(selector: String) async throws -> String { submitted ? "submitted" : "" }
        func exists(selector: String) async throws -> Bool { selector.contains("stop") ? false : true }
        func pageText() async throws -> String { "chat ready" }
        func currentURL() async throws -> String { "https://kimi.com/chat" }
        func cookies() async throws -> [BrowserCookie] { [] }
        func setCookies(_ cookies: [BrowserCookie]) async throws {}
        func screenshot(selector: String?) async throws -> Data { Data() }
        func wait(ms: Int) async {}
    }

    struct RecordingExecutor: WebToolExecutor {
        var calls = LockedCalls()
        func execute(_ call: WebToolCall) async -> String {
            calls.append(call)
            return "should not execute"
        }
        func execute(_ call: WebToolCall, userApproved: Bool) async -> String {
            await execute(call)
        }
    }

    final class LockedCalls: @unchecked Sendable {
        var storage: [WebToolCall] = []
        let lock = NSLock()
        func append(_ call: WebToolCall) { lock.lock(); storage.append(call); lock.unlock() }
        func snapshot() -> [WebToolCall] { lock.lock(); defer { lock.unlock() }; return storage }
    }

    @Test("latest response reads the LAST assistant element, not the first (F-LLM-3)")
    func latestResponseReadsLastElement() async throws {
        let bridge = ApprovalBridge()
        bridge.firstText = "OLD ANSWER"
        bridge.lastText = "NEW ANSWER"
        let driver = WebChatDriver(
            bridge: bridge,
            executor: ClosureWebToolExecutor { _ in "unused" },
            selectors: WebVendorSelectors(input: "textarea", sendButton: "button.send", responseContainer: "div.response", stopButton: "button.stop"),
            config: WebProviderConfig(vendor: .kimi, maxToolIterations: 1, acknowledgedToS: true),
            projectRoot: "/tmp",
            accessLevel: .askBeforeChanges,
            pollIntervalMs: 0,
            stabilityChecks: 1,
            injectModelAndEffortEnabled: false,
            approvalWaitSeconds: 0
        )
        #expect(try await driver.readLatestResponse() == "NEW ANSWER")
    }

    @Test("real bridge selects the last matching element via querySelectorAll (F-LLM-3)")
    func realBridgeReadsLastElement() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/AntiBrowserAutomationBridge+Reads.swift")
        #expect(source.contains("querySelectorAll"))
        #expect(source.contains("els[els.length - 1]"))
    }

    @Test("ask-before-changes: gated tool is not executed and the model receives an honest decline")
    func mutationIsBlockedBeforeExecution() async {
        let bridge = ApprovalBridge()
        let calls = LockedCalls()
        let executor = ClosureWebToolExecutor { call in
            calls.append(call)
            return "should not execute"
        }
        // approvalBox == nil (unit-test default): the driver auto-declines the
        // gated call after a zero-second wait and feeds the decline back to
        // the model instead of executing it.
        let driver = WebChatDriver(
            bridge: bridge,
            executor: executor,
            selectors: WebVendorSelectors(input: "textarea", sendButton: "button.send", responseContainer: "div.response", stopButton: "button.stop"),
            config: WebProviderConfig(vendor: .kimi, maxToolIterations: 3, acknowledgedToS: true),
            projectRoot: "/tmp",
            accessLevel: .askBeforeChanges,
            pollIntervalMs: 0,
            stabilityChecks: 1,
            injectModelAndEffortEnabled: false,
            approvalWaitSeconds: 0
        )
        var events: [WebChatEvent] = []
        await driver.runTurn(userMessage: "edit", isFirstMessage: false) { events.append($0) }
        #expect(calls.snapshot().isEmpty)
        // The approval request was surfaced (the interactive card's event),
        // the tool itself was never executed, and the model received the
        // honest decline as a tool_result.
        #expect(events.contains { event in
            if case .approvalRequest(let request) = event { return request.tool == "write_file" }
            return false
        })
        #expect(events.contains { event in
            if case .toolResult(let name, let result) = event {
                return name == "write_file" && result.contains("declined")
            }
            return false
        })
    }

    struct ClosureWebToolExecutor: WebToolExecutor {
        let body: (WebToolCall) async -> String
        func execute(_ call: WebToolCall) async -> String { await body(call) }
        func execute(_ call: WebToolCall, userApproved: Bool) async -> String { await body(call) }
    }
}
