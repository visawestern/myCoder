import Foundation
import Testing
@testable import myCoder

/// Покрытие AppActionRouter+Helpers — низкоуровневые параметр-хелперы.
@MainActor
@Suite("AppActionRouter+Helpers — language/json/bool/int/require")
struct AppActionRouterHelpersTests {

    // MARK: - language

    @Test("language: прямые rawValue и синонимы")
    func languageMapping() {
        #expect(AppActionRouter.language(named: "en") == .english)
        #expect(AppActionRouter.language(named: "EN") == .english)
        #expect(AppActionRouter.language(named: "english") == .english)
        #expect(AppActionRouter.language(named: "ru") == .russian)
        #expect(AppActionRouter.language(named: "Spanish") == .spanish)
        #expect(AppActionRouter.language(named: "fr") == .french)
        #expect(AppActionRouter.language(named: "de") == .german)
        #expect(AppActionRouter.language(named: "zh") == .chineseSimplified)
        #expect(AppActionRouter.language(named: "ja") == .japanese)
        #expect(AppActionRouter.language(named: "ko") == .korean)
        #expect(AppActionRouter.language(named: "pt") == .portuguese)
        #expect(AppActionRouter.language(named: "ar") == .arabic)
        #expect(AppActionRouter.language(named: "xx") == nil)
        #expect(AppActionRouter.language(named: "") == nil)
    }

    // MARK: - stateName

    @Test("language: испанский и португальский синонимы")
    func languageIberianAliases() {
        #expect(AppActionRouter.language(named: "es") == .spanish)
        #expect(AppActionRouter.language(named: "Spanish") == .spanish)
        #expect(AppActionRouter.language(named: "pt") == .portuguese)
        #expect(AppActionRouter.language(named: "Portuguese") == .portuguese)
    }

    @Test("stateName: все состояния")
    func stateNameCases() {
        #expect(AppActionRouter.shared.stateName(.done) == "done")
        #expect(AppActionRouter.shared.stateName(.pending) == "pending")
        #expect(AppActionRouter.shared.stateName(.upcoming) == "upcoming")
    }

    // MARK: - jsonValue

    @Test("jsonValue: валидный/невалидный/nil")
    func jsonValueCases() {
        let obj = AppActionRouter.shared.jsonValue(#"{"a":1}"#) as? [String: Any]
        #expect(obj?["a"] as? Int == 1)
        let arr = AppActionRouter.shared.jsonValue("[1,2]") as? [Int]
        #expect(arr == [1, 2])
        #expect(AppActionRouter.shared.jsonValue("not json") == nil)
        #expect(AppActionRouter.shared.jsonValue(nil) == nil)
        #expect(AppActionRouter.shared.jsonValue("") == nil)
    }

    // MARK: - requireString / requireBool

    @Test("requireString: есть/нет/пусто")
    func requireStringCases() throws {
        #expect(try AppActionRouter.shared.requireString("a", ["a": "x"]) == "x")
        do {
            _ = try AppActionRouter.shared.requireString("a", [:])
            Issue.record("ожидали missingParameter")
        } catch is AppActionError {
            // ожидаемая ошибка
        } catch { Issue.record("тип: \(error)") }
        do {
            _ = try AppActionRouter.shared.requireString("a", ["a": ""])
            Issue.record("ожидали missingParameter для пустой строки")
        } catch is AppActionError {
            // ожидаемая ошибка
        } catch { Issue.record("тип: \(error)") }
    }

    @Test("requireBool: true/false/отсутствует/неверный тип")
    func requireBoolCases() throws {
        #expect(try AppActionRouter.shared.requireBool("b", ["b": true]))
        #expect(try AppActionRouter.shared.requireBool("b", ["b": "true"]))
        #expect(try AppActionRouter.shared.requireBool("b", ["b": false]) == false)
        // Int трактуется как Bool (42 → true).
        #expect(try AppActionRouter.shared.requireBool("b", ["b": 42]))
        do {
            _ = try AppActionRouter.shared.requireBool("b", [:])
            Issue.record("ожидали missingParameter")
        } catch is AppActionError {
            // ожидаемая ошибка
        } catch { Issue.record("тип: \(error)") }
        do {
            _ = try AppActionRouter.shared.requireBool("b", ["b": 2.5])
            Issue.record("ожидали missingParameter для неверного типа")
        } catch is AppActionError {
            // ожидаемая ошибка
        } catch { Issue.record("тип: \(error)") }
    }

    // MARK: - bool

    @Test("bool: Bool/Int/String-варианты/прочее")
    func boolCases() {
        #expect(AppActionRouter.shared.bool(true) == true)
        #expect(AppActionRouter.shared.bool(false) == false)
        #expect(AppActionRouter.shared.bool(1) == true)
        #expect(AppActionRouter.shared.bool(0) == false)
        #expect(AppActionRouter.shared.bool("true") == true)
        #expect(AppActionRouter.shared.bool("1") == true)
        #expect(AppActionRouter.shared.bool("yes") == true)
        #expect(AppActionRouter.shared.bool("false") == false)
        #expect(AppActionRouter.shared.bool("0") == false)
        #expect(AppActionRouter.shared.bool("no") == false)
        #expect(AppActionRouter.shared.bool("maybe") == nil)
        #expect(AppActionRouter.shared.bool(2.5) == nil)
        #expect(AppActionRouter.shared.bool(nil) == nil)
    }

    // MARK: - int

    @Test("int: Int/String/Double/прочее")
    func intCases() {
        #expect(AppActionRouter.shared.int(5) == 5)
        #expect(AppActionRouter.shared.int("42") == 42)
        #expect(AppActionRouter.shared.int("abc") == nil)
        #expect(AppActionRouter.shared.int(3.7) == 3)
        #expect(AppActionRouter.shared.int(true) == nil)
        #expect(AppActionRouter.shared.int(nil) == nil)
    }
}
