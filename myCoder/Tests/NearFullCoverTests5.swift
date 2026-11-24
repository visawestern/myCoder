import Foundation
import Testing
@testable import myCoder

/// Пятый батч точечных тестов: AppLanguage.id, ExecutionStepSegment header,
/// AppState.migrateLegacyPreferences (изолированный UserDefaults).
@Suite("Почти полное покрытие — пятый батч")
struct NearFullCoverTests5 {

    @Test("AppLanguage.id == rawValue, from(stored)")
    func appLanguageID() {
        for lang in AppLanguage.allCases {
            #expect(lang.id == lang.rawValue)
            #expect(AppLanguage.from(stored: lang.rawValue) == lang)
        }
        #expect(AppLanguage.from(stored: "unknown") == .english)
    }

    @Test("ExecutionStepSegment.showsStepHeader")
    func stepSegmentHeader() {
        let seg = ExecutionStepSegment(id: "1", stepNumber: 2, isComplete: false,
                                       isActive: true, parts: [])
        #expect(seg.showsStepHeader)
        let plain = ExecutionStepSegment(id: "2", stepNumber: 0, isComplete: false,
                                         isActive: false, parts: [])
        #expect(!plain.showsStepHeader)
    }

    @Test("migrateLegacyPreferences: читает legacy-ключи без падения")
    @MainActor
    func migrateLegacyPreferences() {
        let defaults = UserDefaults(suiteName: "migrate-\(UUID().uuidString)")!
        defaults.set("Plan mode", forKey: "com.mycoder.accessLevel")
        defaults.set("mimo-auto", forKey: "com.mycoder.selectedProviderID")
        let state = AppState(defaults: defaults)
        state.migrateLegacyPreferences()
        // Legacy anonymous provider selection is cleaned up.
        #expect(defaults.string(forKey: "com.mycoder.selectedProviderID") == nil)
    }
}
