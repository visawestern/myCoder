import Foundation
import Testing
@testable import myCoder

/// Непокрытые ветви `checkInterruptions`: captcha, logout, hard quota и
/// transient overload. Fake bridge изBasic-сьюта переиспользуется, сеть не
/// используется.
@MainActor
@Suite("WebChatDriver — прерывания сессии", .serialized)
struct WebChatDriverInterruptionEdgeTests {

    private let selectors = WebVendorSelectors(
        input: "textarea", sendButton: "button.send",
        responseContainer: "div.response", stopButton: "button.stop"
    )

    private func driver(_ bridge: WebChatDriverTests.FakeBridge,
                        vendor: WebChatVendor = .kimi, model: String = "K3") -> WebChatDriver {
        var result = WebChatDriver(
            bridge: bridge,
            executor: WebChatDriverTests.RecordingExecutor(),
            selectors: selectors,
            config: WebProviderConfig(vendor: vendor, selectedModel: model, toolCallDelayMs: 0, acknowledgedToS: true),
            projectRoot: "/proj",
            accessLevel: .askBeforeChanges
        )
        result.injectModelAndEffortEnabled = false
        result.pollIntervalMs = 0
        return result
    }

    @Test("captcha page produces a screenshot event with honest PNG bytes")
    func captchaInterruption() async throws {
        let bridge = WebChatDriverTests.FakeBridge(responses: [])
        bridge.pageTextValue = "verify you are human"
        var events: [WebChatEvent] = []
        let event = try await driver(bridge).checkInterruptions(
            emit: { events.append($0) }, limitStability: LimitStabilityBox())
        if let event { events.append(event) }
        #expect(events.contains { if case .captchaDetected(let png) = $0 { return !png.isEmpty }; return false })
    }

    @Test("login redirect is reported as logout, not as a model answer")
    func loggedOutInterruption() async throws {
        let bridge = WebChatDriverTests.FakeBridge(responses: [])
        bridge.url = "https://kimi.com/login"
        let event = try await driver(bridge).checkInterruptions(
            emit: { _ in }, limitStability: LimitStabilityBox())
        if case .loggedOut? = event { } else { Issue.record("expected loggedOut, got \(event)") }
    }

    @Test("readLatestResponse: primary selector, fallback selector и чистка DOM-мусора")
    func latestResponseFallbacks() async throws {
        let bridge = WebChatDriverTests.FakeBridge(responses: [])
        bridge.selectorTexts = ["div.response": "primary answer"]
        let turnDriver = driver(bridge)
        #expect(try await turnDriver.readLatestResponseRaw() == "primary answer")

        bridge.selectorTexts = [
            "div.response": "  ",
            "div[data-message-author-role='assistant']": "fallback answer"
        ]
        #expect(try await turnDriver.readLatestResponseRaw() == "fallback answer")

        bridge.selectorTexts = [
            "div.response": "Ответ\nКопировать\nТулы\n最后一"
        ]
        let sanitized = try await turnDriver.readLatestResponse()
        #expect(sanitized.contains("Ответ"))
        #expect(!sanitized.contains("Копировать"))
    }

    @Test("composerStillHolds: JS opinion and conservative nil fallback")
    func composerStillHoldsBranches() async {
        let bridge = WebChatDriverTests.FakeBridge(responses: [])
        let turnDriver = driver(bridge)
        bridge.evaluateValue = true
        #expect(await turnDriver.composerStillHolds("hello world"))
        bridge.evaluateValue = false
        #expect(await turnDriver.composerStillHolds("hello world") == false)
        // An unreadable DOM must not be mistaken for "composer empty".
        bridge.evaluateValue = nil
        #expect(await turnDriver.composerStillHolds("hello world"))
        #expect(bridge.evaluatedScripts.allSatisfy { $0.contains("querySelectorAll") })
    }

    @Test("hard Kimi quota and transient overload are distinguished after 3 polls")
    func limitInterruptionKinds() async throws {
        let box = LimitStabilityBox()
        let transient = WebChatDriverTests.FakeBridge(responses: [])
        transient.pageTextValue = "Too many people are chatting with Kimi right now"
        #expect(try await driver(transient).checkInterruptions(emit: { _ in }, limitStability: box) == nil)
        #expect(try await driver(transient).checkInterruptions(emit: { _ in }, limitStability: box) == nil)
        let overload = try await driver(transient, model: "Быстрый").checkInterruptions(
            emit: { _ in }, limitStability: box)
        if case .kimiOverloaded? = overload { } else { Issue.record("expected kimiOverloaded, got \(String(describing: overload))") }

        let hardBox = LimitStabilityBox()
        let hard = WebChatDriverTests.FakeBridge(responses: [])
        hard.url = "https://kimi.com/membership/pricing"
        hard.pageTextValue = "quota exceeded"
        for _ in 0..<2 {
            #expect(try await driver(hard).checkInterruptions(emit: { _ in }, limitStability: hardBox) == nil)
        }
        let quota = try await driver(hard).checkInterruptions(emit: { _ in }, limitStability: hardBox)
        if case .kimiQuotaExhausted? = quota { } else { Issue.record("expected kimiQuotaExhausted, got \(String(describing: quota))") }
    }
}
