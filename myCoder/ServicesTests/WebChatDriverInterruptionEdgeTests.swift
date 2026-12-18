import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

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
                        executor: WebChatDriverTests.RecordingExecutor? = nil,
                        vendor: WebChatVendor = .kimi, model: String = "K3", access: AccessLevel = .askBeforeChanges) -> WebChatDriver {
        var result = WebChatDriver(
            bridge: bridge,
            executor: executor ?? WebChatDriverTests.RecordingExecutor(),
            selectors: selectors,
            config: WebProviderConfig(vendor: vendor, selectedModel: model, toolCallDelayMs: 0, acknowledgedToS: true),
            projectRoot: "/proj",
            accessLevel: access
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

    @Test("injectParameters: кастомные параметры идут в DOM только при известных ключах")
    func parameterInjectionGuards() async {
        let bridge = WebChatDriverTests.FakeBridge(responses: [])
        let turnDriver = driver(bridge)
        await turnDriver.injectParameters(ModelCallParameters(),
                                          profile: WebModelParameterProfile())
        #expect(bridge.evaluatedScripts.isEmpty)

        await turnDriver.injectParameters(ModelCallParameters(temperature: 0.4),
                                          profile: WebModelParameterProfile())
        #expect(bridge.evaluatedScripts.isEmpty)

        let customized = ModelCallParameters(temperature: 0.4, maxTokens: 200)
        let profile = WebModelParameterProfile(availableKeys: ["temperature", "max_tokens"])
        await turnDriver.injectParameters(customized, profile: profile)
        #expect(bridge.evaluatedScripts.count == 1)
        #expect(bridge.evaluatedScripts.first?.contains("temperature") == true)
    }

    @Test("read_file image marker is parsed into MIME + base64 data")
    func attachedImageMarkerParsing() {
        let data = Data([0x89, 0x50, 0x4E, 0x47])
        let marker = "ATTACHED_IMAGE:image/png:\(data.base64EncodedString())"
        let parsed = ProjectWebToolExecutor.parseAttachedImage(from: marker)
        #expect(parsed?.mime == "image/png")
        #expect(parsed?.data == data)
        #expect(ProjectWebToolExecutor.parseAttachedImage(from: "plain text") == nil)
        #expect(ProjectWebToolExecutor.parseAttachedImage(from: "ATTACHED_IMAGE:image/png:!!!") == nil)
    }

    @Test("extractTranscriptFromDOM: JS-результат и честная пустота")
    func transcriptExtraction() async {
        let bridge = WebChatDriverTests.FakeBridge(responses: [])
        let turnDriver = driver(bridge)
        bridge.evaluateValue = "USER: привет\n\nASSISTANT: здравствуй"
        #expect(await turnDriver.extractTranscriptFromDOM()
            == "USER: привет\n\nASSISTANT: здравствуй")
        #expect(bridge.evaluatedScripts.last?.contains("data-message-author-role") == true)
        bridge.evaluateValue = nil
        #expect(await turnDriver.extractTranscriptFromDOM().isEmpty)
    }

    @Test("runTurn: невалидный tool-call даёт validation error без исполнения")
    func invalidCallIsNotExecuted() async {
        let invalid = """
        ```tool
        {"name":"write_file","args":{}}
        ```
        """
        let bridge = WebChatDriverTests.FakeBridge(responses: [invalid, "done"])
        let exec = WebChatDriverTests.RecordingExecutor()
        var events: [WebChatEvent] = []
        await driver(bridge, access: .fullAccess).runTurn(userMessage: "создай файл", isFirstMessage: false) {
            events.append($0)
        }
        #expect(exec.executed.isEmpty)
        #expect(events.contains {
            if case .toolResult(_, let result) = $0 { return result.contains("error") || result.contains("path") || result.contains("missing") }
            return false
        })
        #expect(events.contains(.final("done")))
    }

    @Test("runTurn: обрезанный tool-call не исполняется, модель получает честный re-emit", arguments: [
        #"call {"name": "list_dir", "arguments"#,
        "```tool\n" + #"{"name":"write_file","args":{"path":"broken.txt","content":"cut"}"# + "\n```"
    ])
    func truncatedCallIsNotExecuted(_ truncated: String) async {
        let bridge = WebChatDriverTests.FakeBridge(responses: [truncated, "done"])
        let exec = WebChatDriverTests.RecordingExecutor()
        var events: [WebChatEvent] = []
        await driver(bridge, executor: exec, access: .fullAccess).runTurn(userMessage: "список", isFirstMessage: false) {
            events.append($0)
        }
        #expect(exec.executed.isEmpty)
        #expect(events.contains {
            if case .toolResult(_, let result) = $0 { return result.contains("cut off mid-JSON") }
            return false
        })
        #expect(events.contains(.final("done")))
    }

    @Test("runTurn: пустой ответ вендора не завершает ход, просьба перегенерировать повторяется")
    func emptyPlaceholderKeepsRetrying() async {
        let placeholder = "The current content is empty, please regenerate."
        let bridge = WebChatDriverTests.FakeBridge(responses: [placeholder, placeholder, placeholder, "done"])
        var events: [WebChatEvent] = []
        await driver(bridge).runTurn(userMessage: "привет", isFirstMessage: false) {
            events.append($0)
        }
        #expect(!events.contains {
            if case .error = $0 { return true }
            return false
        })
        #expect(events.contains(.final("done")))
        #expect(bridge.logicalTyped.filter { $0.contains("regenerate") }.count == 3)
    }

    @Test("runTurn skipSend: уже отправленное сообщение не дублируется")
    func skipSendPath() async {
        let bridge = WebChatDriverTests.FakeBridge(responses: ["done"])
        bridge.responseIndex = 0 // сообщение уже отправлено до вызова
        let turnDriver = driver(bridge)
        var events: [WebChatEvent] = []
        await turnDriver.runTurn(userMessage: "already sent", isFirstMessage: false,
                                 emit: { events.append($0) },
                                 skipSend: true, preSendFingerprint: "pre-send-fp")
        #expect(bridge.typed.isEmpty)
        #expect(events.contains(.final("done")))

        let plain = WebChatDriverTests.FakeBridge(responses: ["done"])
        plain.responseIndex = 0
        plain.fingerprintQueue = ["before", "after"]
        var plainEvents: [WebChatEvent] = []
        await driver(plain).runTurn(userMessage: "already sent", isFirstMessage: false,
                                    emit: { plainEvents.append($0) },
                                    skipSend: true, preSendFingerprint: nil)
        #expect(plain.typed.isEmpty)
        #expect(plainEvents.contains(.final("done")))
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
