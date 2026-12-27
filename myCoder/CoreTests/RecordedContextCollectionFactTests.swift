import Foundation
import Testing
@testable import MyCoderCore

@Suite("Recorded collection evidence, not execution")
struct RecordedContextCollectionFactTests {
    @Test("Known effective modes and the entered or skipped branch are independent recorded facts")
    func knownModesRoundTrip() throws {
        let date = Date(timeIntervalSinceReferenceDate: 0.125)
        let variants: [(ContextMode, Bool, AppLocalizationKey)] = [
            (.normal, false, .locContextModeNormal),
            (.pointContext, true, .locPointContext),
            (.pointContext, false, .locPointContext),
            (.orchestrator, true, .locContextModeOrchestrator),
            (.orchestrator, false, .locContextModeOrchestrator)
        ]
        for (mode, entered, key) in variants {
            let fact = RecordedContextCollectionFact(mode: mode, enteredPointCollection: entered, observedAt: date)
            let restored = try JSONDecoder().decode(RecordedContextCollectionFact.self,
                                                    from: JSONEncoder().encode(fact))
            #expect(restored == fact)
            let en = RecordedContextCollectionLabels(fact: restored, language: .english)
            let ru = RecordedContextCollectionLabels(fact: restored, language: .russian)
            let enMode = AppLocalization.string(key, language: .english)
            let ruMode = AppLocalization.string(key, language: .russian)
            let enBranch = entered ? "Point collection entered" : "Point collection not entered"
            let ruBranch = entered ? "Вход в точечный сбор" : "Без входа в точечный сбор"
            #expect(en.details == "Recorded mode at collection entry: \(enMode) · \(enBranch) · 2001-01-01T00:00:00.125Z (UTC)")
            #expect(ru.details == "Записанный режим при входе в сбор контекста: \(ruMode) · \(ruBranch) · 2001-01-01T00:00:00.125Z (UTC)")
            #expect(en.limitation == "This is only the observed collection decision. No shift ID, retry attempt, provider call or result is established.")
        }
    }

    @Test("Unknown stored mode does not become the current or normal mode")
    func unknownModeIsNotInferred() throws {
        let raw = #"{"modeRaw":"future-unrecognized-mode","enteredPointCollection":false,"observedAt":0}"#
        let fact = try JSONDecoder().decode(RecordedContextCollectionFact.self, from: Data(raw.utf8))
        #expect(fact.modeRaw == "future-unrecognized-mode")
        #expect(!fact.enteredPointCollection)
        let labels = RecordedContextCollectionLabels(fact: fact, language: .english)
        #expect(labels.details == "Recorded mode at collection entry: Unknown recorded mode · Point collection not entered · 2001-01-01T00:00:00Z (UTC)")
        for language in AppLanguage.allCases {
            let displayed = RecordedContextCollectionLabels(fact: fact, language: language)
            #expect(!displayed.details.isEmpty && !displayed.limitation.isEmpty)
            #expect(!displayed.details.contains("future-unrecognized-mode"))
        }
    }
}
