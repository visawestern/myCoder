import Synchronization
import XCTest
@testable import MyCoderCore

/// TDD: localization infrastructure must resolve strings in the current language.
/// Red test: before integration, hardcoded strings are not localized.
final class LocalizationIntegrationTests: XCTestCase {

    override func setUp() {
        super.setUp()
        LocalizationRuntime.currentLanguage = .english
    }

    override func tearDown() {
        // Cross-suite isolation: XCTest runs share the process with
        // swift-testing suites; leaving .russian here poisons suites that
        // assert English strings (NotificationService, SendChain, presenter).
        LocalizationRuntime.currentLanguage = .english
        super.tearDown()
    }

    func testEnglishReturnsKeyAsIs() {
        LocalizationRuntime.currentLanguage = .english
        let result = L.t("New task")
        XCTAssertEqual(result, "New task")
    }

    func testRussianReturnsTranslation() {
        LocalizationRuntime.currentLanguage = .russian
        let result = L.t("New task")
        XCTAssertEqual(result, "Новая задача")
    }

    func testMissingKeyReturnsKeyAsIs() {
        LocalizationRuntime.currentLanguage = .russian
        let result = L.t("UNKNOWN_KEY_THAT_DOES_NOT_EXIST")
        XCTAssertEqual(result, "UNKNOWN_KEY_THAT_DOES_NOT_EXIST")
    }

    func testFormatArgsWork() {
        LocalizationRuntime.currentLanguage = .russian
        let result = L.t("Tool-call delay: %d ms", 800)
        XCTAssertEqual(result, "Задержка вызова инструментов: 800 мс")
    }

    func testSidebarStringsAreLocalized() {
        LocalizationRuntime.currentLanguage = .russian
        XCTAssertEqual(L.t("New task"), "Новая задача")
        XCTAssertEqual(L.t("Search"), "Поиск")
    }

    func testSettingsStringsAreLocalized() {
        LocalizationRuntime.currentLanguage = .russian
        XCTAssertEqual(L.t("Models"), "Модели")
        XCTAssertEqual(L.t("Providers"), "Провайдеры")
    }

    func testCacheServesRepeatedLookupsAndRespectsLanguage() {
        // S1e: L.t is called thousands of times per layout pass; the
        // resolution (enum raw-value scan + dictionary) is cached per
        // (language, key). Repeated calls must not grow the cache, and a
        // language switch must resolve in the new language.
        LocalizationRuntime.currentLanguage = .russian
        _ = L.t("New task")
        let afterFirst = LocalizationRuntime.cachedTranslationCount
        XCTAssertGreaterThan(afterFirst, 0)
        _ = L.t("New task")
        _ = L.t("New task")
        XCTAssertEqual(LocalizationRuntime.cachedTranslationCount, afterFirst)
        LocalizationRuntime.currentLanguage = .english
        XCTAssertEqual(L.t("New task"), "New task")
        LocalizationRuntime.currentLanguage = .russian
        XCTAssertEqual(L.t("New task"), "Новая задача")
    }

    func testConcurrentLookupsAreConsistent() {
        LocalizationRuntime.currentLanguage = .russian
        let results = Mutex<[String]>([])
        DispatchQueue.concurrentPerform(iterations: 200) { _ in
            let value = L.t("Search")
            results.withLock { $0.append(value) }
        }
        let snapshot = results.withLock { $0 }
        XCTAssertEqual(snapshot.count, 200)
        XCTAssertTrue(snapshot.allSatisfy { $0 == "Поиск" })
    }
}
