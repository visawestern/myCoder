import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `WebChatDriver+Overload`: гашение модалки перегруза Kimi
/// (`dismissOverloadModal`) и аварийное переключение на «Быстрый»
/// (`switchToFastModel`) — включая ветки «модаль закрылась кнопкой»,
/// «модали нет», «Fast не подтвердился», «клик не прошёл» и «нет селектора
/// кнопки модели» (custom-вендор).
///
/// Входы: фейковый мост протокола `BrowserAutomationBridge` со scripted-JS
/// (dispatch по содержимому скрипта — как в python-фейке движка) и seeded
/// `WebProviderStore`. Выходы: возвраты методов, события emit, записанная
/// модель в хранилище, журнал вызовов моста. Зависимости: чистые, без сети.
@MainActor
@Suite("WebChatDriver — overload-модалка и аварийный Fast", .serialized)
struct WebChatDriverOverloadTests {

    /// Изолированный домен: `switchToFastModel` пишет конфиг, а соседние
    /// suite'ы в полном прогоне перезаписывают `UserDefaults.standard`
    /// (2-секундный кэш `WebProviderStore` отдавал чужие данные).
    private let storeDefaults = UserDefaults(
        suiteName: "webchat-overload-\(UUID().uuidString)")!

    /// Фейковый мост: ответы JS определяются содержимым скрипта.
    private final class OverloadBridge: BrowserAutomationBridge {
        /// Ответы dismiss-петли по индексу (действие → "none"/конец).
        var dismissScript: [String] = []
        var dismissIndex = 0
        /// Что вернёт verify-JS (.current-model).
        var currentModel = ""
        /// Что вернёт JS клика по ярлыку Fast.
        var fastClicked = true
        /// Бросать ли из evaluateJS (путь ошибки).
        var evaluateError: Error?
        var navigateCount = 0
        var waitedMs: [Int] = []
        var clickedSelectors: [String] = []
        var evaluated: [String] = []

        func evaluateJS(_ script: String) async throws -> Any? {
            evaluated.append(script)
            if let evaluateError { throw evaluateError }
            // verify: текущая модель после клика.
            if script.contains(".current-model") { return currentModel }
            // клик по ярлыку быстрой модели.
            if script.contains("'Быстрый'") || script.contains("'Fast'") || script.contains("'快速'") {
                return fastClicked
            }
            // dismiss-петля возвращает строку-действие.
            if script.contains("return 'none'") {
                if dismissIndex < dismissScript.count {
                    defer { dismissIndex += 1 }
                    return dismissScript[dismissIndex]
                }
                return "none"
            }
            // removeModal / blockCSS → Bool.
            if script.contains("getComputedStyle") { return true }
            return nil
        }

        func navigate(to url: String) async throws { navigateCount += 1 }
        func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {}
        func click(selector: String) async throws { clickedSelectors.append(selector) }
        func readText(selector: String) async throws -> String { "" }
        func exists(selector: String) async throws -> Bool { true }
        func pageText() async throws -> String { "" }
        func currentURL() async throws -> String { "https://www.kimi.ai/" }
        func cookies() async throws -> [BrowserCookie] { [] }
        func setCookies(_ cookies: [BrowserCookie]) async throws {}
        func setLocalStorage(_ values: [String: String]) async throws {}
        func screenshot(selector: String?) async throws -> Data { Data() }
        func stopGeneration() async throws {}
        func wait(ms: Int) async { waitedMs.append(ms) }
        func readModelItems(modelItemSelector: String) async throws -> [String] { [] }
        func readModelCandidates(modelItemSelector: String) async throws -> [WebModelDOMItem] { [] }
        func clickVisibleTextExact(selector: String, text: String) async throws -> Bool { true }
        func readVisibleModelCandidates() async throws -> [WebModelDOMItem] { [] }
    }

    private final class NoopExecutor: WebToolExecutor, @unchecked Sendable {
        func execute(_ call: WebToolCall) async -> String { "" }
        func execute(_ call: WebToolCall, userApproved: Bool) async -> String { "" }
    }

    private func selectors() -> WebVendorSelectors {
        WebVendorSelectors(input: "textarea", sendButton: "button.send",
                           responseContainer: "div.response", stopButton: "button.stop")
    }

    private func makeDriver(bridge: OverloadBridge,
                            vendor: WebChatVendor = .kimi,
                            models: [String] = []) -> WebChatDriver {
        WebChatDriver(
            bridge: bridge,
            executor: NoopExecutor(),
            selectors: selectors(),
            // Фиксированный id: соседние suites пишут в общий store (2-секундный
            // кэш load() может вернуть чужие конфиги), поэтому persist-проверки
            // ищут по id, а не по позиции в списке (проверено в чанковом прогоне).
            config: WebProviderConfig(
                id: "overload-test-provider", vendor: vendor,
                toolCallDelayMs: 0, maxToolIterations: 1, acknowledgedToS: true,
                discoveredModels: models.map { WebProviderModel(name: $0) }),
            projectRoot: "/tmp",
            accessLevel: .askBeforeChanges,
            providerStoreDefaults: storeDefaults)
    }

    /// Сохранённый тестовый конфиг (по фиксированному id) из изолированного
    /// домена — без 2-секундного кэша стандартного домена.
    private func storedConfig() -> WebProviderConfig? {
        WebProviderStore.load(defaults: storeDefaults)
            .first(where: { $0.id == "overload-test-provider" })
    }

    /// Чистит изолированный домен.
    private func cleanStore() {
        WebProviderStore.save([], defaults: storeDefaults)
        storeDefaults.removeObject(forKey: WebProviderStore.storageKey)
    }

    // MARK: - dismissOverloadModal

    @Test("dismissOverloadModal: кнопка закрытия нажата — evaluate вызван")
    func dismissModalCloses() async {
        cleanStore()
        let bridge = OverloadBridge()
        let driver = makeDriver(bridge: bridge)
        await driver.dismissOverloadModal()
        #expect(bridge.evaluated.count == 1)
        #expect(bridge.evaluated.first?.contains("isVisible") == true)
    }

    @Test("dismissOverloadModal: evaluate бросает — молчаливый no-op")
    func dismissModalSwallowsError() async {
        cleanStore()
        let bridge = OverloadBridge()
        bridge.evaluateError = NSError(domain: "test", code: 1)
        let driver = makeDriver(bridge: bridge)
        await driver.dismissOverloadModal()
        #expect(bridge.evaluated.count == 1)
    }

    // MARK: - switchToFastModel — успешные пути

    @Test("switchToFastModel: модалка закрывается кнопкой → Fast подобран и сохранён")
    func switchFastAfterButtonDismiss() async throws {
        cleanStore()
        let bridge = OverloadBridge()
        // Первая итерация гасит модаль кнопкой, дальше модали нет.
        bridge.dismissScript = ["btn-sub:Понятно"]
        bridge.currentModel = "Быстрый"
        let driver = makeDriver(bridge: bridge, models: ["Быстрый"])

        var events: [WebChatEvent] = []
        let ok = await driver.switchToFastModel(emit: { events.append($0) })
        #expect(ok)
        #expect(bridge.navigateCount == 1)
        // Проверка модели: evaluate с current-model вызван.
        #expect(bridge.evaluated.contains { $0.contains(".current-model") })
        // Пауза после подтверждённого клика (1500мс).
        #expect(bridge.waitedMs.contains(1500))
        // Выбор модели persisted в хранилище.
        #expect(storedConfig()?.selectedModel == "Быстрый")
    }

    @Test("switchToFastModel: модали нет — короткий путь до Fast")
    func switchFastWithoutModal() async throws {
        cleanStore()
        let bridge = OverloadBridge()
        // Пустой dismissScript → каждый ответ "none" (ветка «модали нет»).
        bridge.currentModel = "Fast"
        let driver = makeDriver(bridge: bridge, models: ["Fast"])

        let ok = await driver.switchToFastModel(emit: { _ in })
        #expect(ok)
        #expect(bridge.navigateCount == 1)
        #expect(storedConfig()?.selectedModel == "Fast")
    }

    @Test("switchToFastModel: 8 итераций гашения — каждая с ответом действия")
    func switchFastDismissLoopRunsEightTimes() async throws {
        cleanStore()
        let bridge = OverloadBridge()
        // Каждая из 8 итераций «что-то нажала», затем модаль уходит.
        bridge.dismissScript = Array(repeating: "close-btn", count: 8)
        bridge.currentModel = "Fast"
        let driver = makeDriver(bridge: bridge, models: ["Fast"])

        let ok = await driver.switchToFastModel(emit: { _ in })
        #expect(ok)
        // Каждая итерация с действием дополнительно снимает модаль.
        #expect(bridge.dismissIndex == 8)
        #expect(bridge.waitedMs.contains(1000))
    }

    @Test("switchToFastModel: клик Fast не нажался → false без persist")
    func switchFastClickFailed() async throws {
        cleanStore()
        let bridge = OverloadBridge()
        bridge.fastClicked = false
        let driver = makeDriver(bridge: bridge, models: ["Fast"])

        let ok = await driver.switchToFastModel(emit: { _ in })
        #expect(!ok)
        #expect(storedConfig() == nil)
    }

    @Test("switchToFastModel: Fast нажат, но модель не подтвердилась → false")
    func switchFastVerificationFailed() async throws {
        cleanStore()
        let bridge = OverloadBridge()
        bridge.currentModel = "K3.1 Pro" // не Быстрый/Fast
        let driver = makeDriver(bridge: bridge, models: ["Fast", "K3.1 Pro"])

        let ok = await driver.switchToFastModel(emit: { _ in })
        #expect(!ok)
        #expect(storedConfig() == nil)
    }

    // MARK: - switchToFastModel — ветки selector'ов

    @Test("switchToFastModel: custom-вендор без catalog-селектора — клик кнопки пропущен")
    func switchFastNoModelButtonSelector() async throws {
        cleanStore()
        let bridge = OverloadBridge()
        bridge.currentModel = "Fast"
        let driver = makeDriver(bridge: bridge, vendor: .custom)

        let ok = await driver.switchToFastModel(emit: { _ in })
        #expect(ok)
        // Кастомный селектор не задан и catalog для custom пуст —
        // клика по кнопке модели не было.
        #expect(bridge.clickedSelectors.isEmpty)
    }

    @Test("switchToFastModel: kimi — каталогная кнопка модели нажата")
    func switchFastClicksCatalogModelButton() async throws {
        cleanStore()
        let bridge = OverloadBridge()
        bridge.currentModel = "Быстрый"
        let driver = makeDriver(bridge: bridge)

        let ok = await driver.switchToFastModel(emit: { _ in })
        #expect(ok)
        #expect(bridge.clickedSelectors.isEmpty == false)
    }
}