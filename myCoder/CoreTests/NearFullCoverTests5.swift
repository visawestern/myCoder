import Foundation
import Testing
@testable import MyCoderCore

/// Пятый батч точечных тестов: AppLanguage.id, ExecutionStepSegment header.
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
}
