import Foundation
import Testing

@testable import MyCoderCore

/// Кэш переводов `L.t` не растёт без предела на динамических ключах.
struct LocalizationCacheTests {

    @Test("Кэш переводов не превышает потолок на динамических ключах")
    func cacheStaysBounded() {
        let limit = LocalizationRuntime.translationCacheLimit
        for index in 0..<(limit + 100) {
            _ = LocalizationRuntime.t("dynamic-key-\(index)", language: .english)
        }
        #expect(LocalizationRuntime.cachedTranslationCount <= limit)
        #expect(LocalizationRuntime.t("Cancel", language: .russian) == "Отмена")
    }
}
