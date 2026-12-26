import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Сырой JSON вердикта цели не должен показываться в пузыре: он превращается
/// в чип со статусом и спойлер с конкретными пунктами.
@MainActor
@Suite("Вердикт цели — чип и спойлер")
struct GoalVerdictPresentationLogicTests {

    @Test("Чистый JSON вердикта распознаётся")
    func parsesPlainJSON() {
        let json = #"{"complete": false, "notDone": ["пункт 1", "пункт 2"], "reason": "не всё готово"}"#
        let presentation = GoalVerdictPresentationLogic.presentation(in: json)
        #expect(presentation?.complete == false)
        #expect(presentation?.notDone == ["пункт 1", "пункт 2"])
        #expect(presentation?.reason == "не всё готово")
        #expect(presentation?.title(language: .russian) == "Сообщено: цель не выполнена")
        #expect(presentation?.sourceNotice(language: .russian) == "Независимость оценки не подтверждена")
    }

    @Test("JSON в ```json-фенсе распознаётся")
    func parsesFencedJSON() {
        let text = """
        ```json
        {"complete": true, "notDone": [], "reason": "всё сделано"}
        ```
        """
        let presentation = GoalVerdictPresentationLogic.presentation(in: text)
        #expect(presentation?.complete == true)
        #expect(presentation?.title(language: .russian) == "Сообщено: цель выполнена")
        #expect(presentation?.sourceNotice(language: .russian) == "Независимость оценки не подтверждена")
        #expect(presentation?.reason == "всё сделано")
    }

    @Test("JSON с текстом вокруг не считается вердиктом")
    func proseAroundJSONIsNotVerdict() {
        let text = "Вот вердикт: {\"complete\": false, \"notDone\": [], \"reason\": \"x\"}"
        #expect(GoalVerdictPresentationLogic.presentation(in: text) == nil)
    }

    @Test("Fenced JSON with trailing explanation is still the original ordinary message")
    func fencedProseIsNotAStandaloneVerdict() {
        let json = #"{"complete":true,"notDone":[],"reason":"claimed complete"}"#
        let messages = [
            "```json\n\(json)\n```\nЭто только пример, задача ещё не выполнена.",
            "```json\n\(json)\n``` and this is only an example.",
            "  \n```json\r\n\(json)\r\n```\r\nNot the actual verdict."
        ]
        for message in messages {
            #expect(GoalVerdictPresentationLogic.presentation(in: message) == nil, "\(message)")
        }
    }

    @Test("Incomplete or annotated fence cannot hide an ordinary message")
    func malformedFencesAreNotVerdicts() {
        let json = #"{"complete":false,"notDone":["missing"],"reason":"not checked"}"#
        let messages = [
            "```json\n\(json)",
            "```json\n\(json)```",
            "```json example only\n\(json)\n```",
            "```json\n\(json)\n```\n```"
        ]
        for message in messages {
            #expect(GoalVerdictPresentationLogic.presentation(in: message) == nil, "\(message)")
        }
    }

    @Test("Plain and complete fenced JSON preserve literal and escaped backticks and recorded values")
    func completeFencesPreserveReportedValues() throws {
        let json = #"{"complete":false,"notDone":["literal `gap`"],"reason":"literal ``` plus escaped \u0060\u0060\u0060\nand newline"}"#
        let plain = try #require(GoalVerdictPresentationLogic.presentation(in: " \t\n\(json)\n "))
        #expect(plain.complete == false)
        #expect(plain.notDone == ["literal `gap`"])
        #expect(plain.reason == "literal ``` plus escaped ```\nand newline")
        let variants = [
            "```\n\(json)\n```",
            "```json\n\(json)\n```",
            " \t\r\n```JSON \r\n\(json)\r\n``` \t\r\n",
            "``` json\n\(json)\n```"
        ]
        for message in variants {
            #expect(GoalVerdictPresentationLogic.presentation(in: message) == plain, "\(message)")
        }
    }

    @Test("Неверный JSON не считается вердиктом")
    func invalidJSONIsNotVerdict() {
        #expect(GoalVerdictPresentationLogic.presentation(in: "{\"foo\": 1}") == nil)
        #expect(GoalVerdictPresentationLogic.presentation(in: "просто ответ") == nil)
    }

    @Test("JSON claims without evidence never turn into independent verification")
    func claimsAreNotIndependentVerification() throws {
        let affirmative = try #require(GoalVerdictPresentationLogic.presentation(
            in: #"{"complete": true, "notDone": [], "reason": "I checked everything"}"#))
        let incomplete = try #require(GoalVerdictPresentationLogic.presentation(
            in: #"{"complete": false, "notDone": ["missing test"], "reason": "not checked"}"#))
        for language in AppLanguage.allCases {
            #expect(affirmative.title(language: language) != incomplete.title(language: language))
            #expect(affirmative.sourceNotice(language: language) == incomplete.sourceNotice(language: language))
            #expect(affirmative.sourceNotice(language: language) == AppLocalization.string(
                .locGoalVerdictIndependenceUnestablished, language: language))
        }
        #expect(affirmative.title(language: .english) == "Reported complete")
        #expect(affirmative.sourceNotice(language: .english) == "Independent review not established")
        #expect(incomplete.notDone == ["missing test"])
        #expect(incomplete.reason == "not checked")
    }

    @Test("All existing app languages have explicit card labels")
    func localizedCardCopy() {
        let keys: [AppLocalizationKey] = [
            .locGoalVerdictReportedComplete, .locGoalVerdictReportedIncomplete,
            .locGoalVerdictIndependenceUnestablished, .locGoalVerdictShowDetails,
            .locGoalVerdictReportedGaps, .locGoalVerdictReportedReason
        ]
        for key in keys {
            let expected: Set<String> = ["en", "ru", "es", "fr", "de", "zh", "ja", "ko", "pt", "ar"]
            let values = AppLocalization.translations[key.rawValue] ?? [:]
            #expect(Set(values.keys) == expected)
            #expect(values.values.allSatisfy { !$0.isEmpty })
        }
    }
}
