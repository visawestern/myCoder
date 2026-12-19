import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Owner report 2026-12-03: в карточке `INPUT REQUIRED` варианты ответа
/// показывались как литеральные `\U043a\U043e\U0439...` вместо русского текста.
///
/// Корень: значения аргументов тула, прошедшие через `NSArray`/`NSDictionary`
/// `description` (OpenStep-нотация), несут escape-последовательности `\UXXXX`
/// вместо символов. Парсеры вопросов теперь декодируют их в реальный текст.
@Suite("Варианты вопроса — декодирование \\U-эскейпов")
struct QuestionOptionsUnicodeTests {

    @Test("\\U-эскейпы в опциях декодируются в символы")
    func decodesEscapesInOptions() {
        let escaped = #"\U041a\U0430\U043a\U043e\U0439 \U0441\U0442\U0438\U043b\U044c?"#
        let options = PlanQuestionLogic.parseOptions([.string(escaped), "вода"])
        #expect(options.count == 2)
        #expect(options[0].label == "Какой стиль?")
    }

    @Test("Обычный текст опций не меняется")
    func plainTextUnchanged() {
        let options = PlanQuestionLogic.parseOptions(["Какой стиль?", "вода"])
        #expect(options.map(\.label) == ["Какой стиль?", "вода"])
    }

    @Test("JSON-строка с \\U-эскейпами тоже декодируется")
    func jsonStringOptionsDecoded() {
        let raw = #"[ "\U041a\U0430\U043a\U043e\U0439?", "вода" ]"#
        let options = PlanQuestionLogic.parseOptions(raw)
        #expect(options.count == 2, "got \(options.map(\.label))")
        #expect(options[0].label == "Какой?")
        #expect(options[1].label == "вода")
    }

    @Test("OpenStep-массив опций декодируется")
    func openStepOptionsDecoded() {
        let raw = """
        (
                "\\U041a\\U0430\\U043a\\U043e\\U0439?",
                "\\U0432\\U043e\\U0434\\U0430"
            )
        """
        let options = PlanQuestionLogic.parseOptions(raw)
        #expect(options.map(\.label) == ["Какой?", "вода"])
    }

    @Test("Вопрос и заголовок тоже декодируются")
    func promptAndHeaderDecoded() {
        let escapedPrompt = #"\U041a\U0430\U043a\U043e\U0439 \U0441\U0442\U0438\U043b\U044c \U0430\U043a\U0432\U0430\U0440\U0438\U0443\U043c\U0430?"#
        let questions = PlanQuestionLogic.parseQuestionsArray([
            ["question": .string(escapedPrompt),
             "options": ["вода"]]
        ])
        let q = questions.first
        #expect(q?.prompt == "Какой стиль аквариума?")
        #expect(q?.options.first?.label == "вода")
    }

    @Test("Опции-объекты [{label}] декодируются")
    func objectOptionsDecoded() {
        let escaped = #"\U0412\U044b\U0441\U043e\U043a\U0438\U0439"#
        let options = PlanQuestionLogic.parseOptions([["label": .string(escaped), "description": #"\U043e\U043f\U0438\U0441"#]])
        #expect(options.count == 1)
        #expect(options[0].label == "Высокий")
        #expect(options[0].description == "опис")
    }
}
