import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

extension WebChatDriverSessionTests {
    @Test("selectModel: кастомный селектор, ожидание меню и клик по модели")
    func selectModelCustomSelector() async throws {
        let bridge = SessionBridge()
        bridge.visibleTextQueue["model-x"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .custom,
                                customSelector: "  #my-model  ")

        try await driver.selectModel("model-x")

        #expect(bridge.clickCalls == ["  #my-model  "])
        #expect(bridge.waitForSelectorCalls.count == 1)
        #expect(bridge.waitForSelectorCalls.first?.selector
                == "div.model-item, [class*='model-item']")
        #expect(bridge.waitForSelectorCalls.first?.timeout == 5000)
        #expect(bridge.visibleTextCalls.first?.text == "model-x")
        #expect(bridge.waitCalls == [500])
    }

    @Test("selectModel: модель не найдена — modelNotFound")
    func selectModelNotFound() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        do {
            try await driver.selectModel("missing-model")
            Issue.record("ожидалась modelNotFound")
        } catch {
            if case WebChatError.modelNotFound(let message) = error {
                #expect(message.contains("missing-model"))
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        #expect(bridge.clickCalls == [".current-model"])
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("selectModel: без селектора — noModelSelector, кликов нет")
    func selectModelNoSelector() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .custom)

        do {
            try await driver.selectModel("m")
            Issue.record("ожидалась noModelSelector")
        } catch {
            if case WebChatError.noModelSelector = error {
                // ожидаемо
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        #expect(bridge.clickCalls.isEmpty)
    }

    @Test("selectModel: ошибка клика пробрасывается")
    func selectModelClickFailure() async {
        let bridge = SessionBridge()
        bridge.clickErrors = ["#sel"]
        let driver = makeDriver(bridge: bridge, vendor: .custom,
                                customSelector: "#sel")

        do {
            try await driver.selectModel("m")
            Issue.record("ожидалась ошибка клика")
        } catch {
            #expect(error is BridgeError)
        }
        #expect(bridge.visibleTextCalls.isEmpty)
    }

    // MARK: - modelSelector

    @Test("modelSelector: custom → catalog → noModelSelector")
    func modelSelectorResolution() throws {
        let customBridge = SessionBridge()
        let custom = makeDriver(bridge: customBridge, vendor: .custom,
                                customSelector: "#custom")
        #expect(try custom.modelSelector() == "#custom")

        // Пустая строка не считается кастомным селектором.
        let emptyBridge = SessionBridge()
        let empty = makeDriver(bridge: emptyBridge, vendor: .kimi,
                               customSelector: "")
        #expect(try empty.modelSelector() == ".current-model")

        let missingBridge = SessionBridge()
        let missing = makeDriver(bridge: missingBridge, vendor: .custom)
        do {
            _ = try missing.modelSelector()
            Issue.record("ожидалась noModelSelector")
        } catch {
            if case WebChatError.noModelSelector = error {
                // ожидаемо
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }

    // MARK: - selectMode

    @Test("selectMode: qwen — меню режимов и клик")
    func selectModeQwen() async throws {
        let bridge = SessionBridge()
        bridge.byTextQueue["Think"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .qwen)

        try await driver.selectMode("Think")

        #expect(bridge.clickCalls == ["[class*='mode-select']"])
        #expect(bridge.waitForSelectorCalls.first?.selector == ".ant-select-item-option")
        #expect(bridge.byTextCalls.first?.text == "Think")
        #expect(bridge.waitCalls == [500])
    }

    @Test("selectMode: qwen — режим не найден")
    func selectModeQwenNotFound() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .qwen)

        do {
            try await driver.selectMode("Image")
            Issue.record("ожидалась modeNotFound")
        } catch {
            if case WebChatError.modeNotFound(let mode) = error {
                #expect(mode == "Image")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("selectMode: kimi — клик по тексту и ошибка поиска")
    func selectModeKimi() async {
        let successBridge = SessionBridge()
        successBridge.byTextQueue["Agent"] = [true]
        let success = makeDriver(bridge: successBridge, vendor: .kimi)
        try? await success.selectMode("Agent")
        #expect(successBridge.byTextCalls.first?.selector
                == "a, button, [role='button']")
        #expect(successBridge.waitCalls == [500])

        let failureBridge = SessionBridge()
        let failure = makeDriver(bridge: failureBridge, vendor: .kimi)
        do {
            try await failure.selectMode("Agent")
            Issue.record("ожидалась modeNotFound")
        } catch {
            if case WebChatError.modeNotFound(let mode) = error {
                #expect(mode == "Agent")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }

    @Test("selectMode: вендор без режимов — только пауза")
    func selectModeDefault() async throws {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .chatgpt)

        try await driver.selectMode("auto")

        #expect(bridge.clickCalls.isEmpty)
        #expect(bridge.byTextCalls.isEmpty)
        #expect(bridge.waitCalls == [500])
    }

    // MARK: - selectThinking

    @Test("selectThinking: qwen — второй кандидат, ошибка ожидания проглочена")
    func selectThinkingQwenSecondLabel() async throws {
        let bridge = SessionBridge()
        bridge.waitForSelectorErrors = [".qwen-chat-v2-dropdown-menu-item, .ant-select-item-option"]
        bridge.byTextQueue["深度思考"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .qwen)

        try await driver.selectThinking(.high)

        #expect(bridge.clickCalls
                == [".qwen-thinking-selector .qwen-chat-v2-dropdown-menu-trigger, .qwen-thinking-selector"])
        #expect(bridge.byTextCalls.map(\.text) == ["Think", "深度思考"])
        #expect(bridge.waitCalls == [500])
    }

    @Test("selectThinking: qwen — ни одна метка не найдена")
    func selectThinkingQwenNotFound() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .qwen)

        do {
            try await driver.selectThinking(.high)
            Issue.record("ожидалась effortNotFound")
        } catch {
            if case WebChatError.effortNotFound(let label) = error {
                #expect(label == "Think")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("selectThinking: kimi — успех и ошибка ожидания меню")
    func selectThinkingKimi() async {
        let successBridge = SessionBridge()
        successBridge.byTextQueue["标准"] = [true]
        let success = makeDriver(bridge: successBridge, vendor: .kimi)
        try? await success.selectThinking(.medium)
        #expect(successBridge.clickCalls == ["[class*='effort']"])
        #expect(successBridge.byTextCalls.first?.selector
                == "[class*='effort-option'], [role='option']")
        #expect(successBridge.waitCalls == [500])

        let failingBridge = SessionBridge()
        failingBridge.waitForSelectorErrors = ["[class*='effort-option'], [role='option']"]
        let failing = makeDriver(bridge: failingBridge, vendor: .kimi)
        do {
            try await failing.selectThinking(.medium)
            Issue.record("ожидалась ошибка ожидания")
        } catch {
            #expect(error is BridgeError)
        }
        #expect(failingBridge.byTextCalls.isEmpty)
    }

    @Test("selectThinking: kimi — метка не найдена")
    func selectThinkingKimiNotFound() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        do {
            try await driver.selectThinking(.high)
            Issue.record("ожидалась effortNotFound")
        } catch {
            if case WebChatError.effortNotFound(let label) = error {
                #expect(label == "深度思考")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("selectThinking: chatgpt и custom — без кликов, только пауза")
    func selectThinkingDefault() async throws {
        let chatGPTBridge = SessionBridge()
        let chatGPT = makeDriver(bridge: chatGPTBridge, vendor: .chatgpt)
        try await chatGPT.selectThinking(.low)
        #expect(chatGPTBridge.clickCalls.isEmpty)
        #expect(chatGPTBridge.waitCalls == [500])

        // custom: effortCandidates == nil → фолбэк на displayName.
        let customBridge = SessionBridge()
        let custom = makeDriver(bridge: customBridge, vendor: .custom)
        try await custom.selectThinking(.medium)
        #expect(customBridge.clickCalls.isEmpty)
        #expect(customBridge.waitCalls == [500])
    }

    // MARK: - waitForPageURLStability

    @Test("waitForPageURLStability: два стабильных чтения завершают ожидание")
    func urlStabilityStable() async {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://kimi.com/chat/x")]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        await driver.waitForPageURLStability()

        #expect(bridge.urlCalls == 3)
        #expect(bridge.waitCalls == [300, 300])
    }

    @Test("waitForPageURLStability: меняющийся URL — выход по таймауту")
    func urlStabilityChanging() async {
        let bridge = SessionBridge()
        bridge.urlGenerator = { .success("https://kimi.com/chat/\($0)") }
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        await driver.waitForPageURLStability(maxMs: 5)

        #expect(bridge.urlCalls > 3)
        #expect(bridge.waitCalls.count == bridge.urlCalls - 1)
        #expect(bridge.waitCalls.allSatisfy { $0 == 300 })
    }

    @Test("waitForPageURLStability: maxMs=0 — одно чтение без пауз")
    func urlStabilityZeroBudget() async {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://kimi.com/chat/x")]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        await driver.waitForPageURLStability(maxMs: 0)

        #expect(bridge.urlCalls == 1)
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("waitForPageURLStability: сбои чтения считаются стабильными")
    func urlStabilityFailures() async {
        let bridge = SessionBridge()
        bridge.urlGenerator = { _ in .failure(BridgeError.scripted) }
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        await driver.waitForPageURLStability()

        #expect(bridge.urlCalls == 3)
        #expect(bridge.waitCalls == [300, 300])
    }

    // MARK: - antiBanDelay

    @Test("antiBanDelay: нулевая база — без паузы")
    func antiBanZeroBase() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .kimi,
                                toolCallDelayMs: 0)
        await driver.antiBanDelay()
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("antiBanDelay: джиттер применяется к базовой задержке")
    func antiBanJitter() async {
        let middleBridge = SessionBridge()
        let middle = makeDriver(bridge: middleBridge, vendor: .kimi,
                                toolCallDelayMs: 1000, randomUnit: 0.5)
        await middle.antiBanDelay()
        #expect(middleBridge.waitCalls == [1000])

        let lowerBridge = SessionBridge()
        let lower = makeDriver(bridge: lowerBridge, vendor: .kimi,
                               toolCallDelayMs: 1000, randomUnit: 0)
        await lower.antiBanDelay()
        #expect(lowerBridge.waitCalls == [800])
    }
}
