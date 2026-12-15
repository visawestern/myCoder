import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Owner report 2026-12-03: аргументы `todo_write` в плане/копии показывались
/// как легаси-OpenStep (`todos=( { content = "\U041e..."; } )`) с литеральными
/// `\UXXXX` вместо русского текста. Отображение аргументов обязано:
/// 1) декодировать `\UXXXX`/`\uXXXX`;
/// 2) показывать нормальный JSON даже для старых сохранённых сообщений.
@Suite("Аргументы тулов — декодирование \\U-эскейпов и легаси-OpenStep")
struct ToolArgumentUnicodeTests {

    @Test("JSON-аргументы с \\U-эскейпами показываются по-русски")
    func jsonArgumentsDecoded() {
        let args = #"{"content":"\U041e\U043f\U0440\U0435\U0434\U0435\U043b\U0438\U0442\U044c"}"#
        let sections = ToolCallPresentationLogic.argumentSections(from: args)
        #expect(sections.count == 1)
        #expect(sections[0].value.contains("Определить"))
        #expect(!sections[0].value.contains("\\U"))
    }

    @Test("Валидный JSON с литеральным \\\\U внутри строки декодируется")
    func literalEscapesInsideValidJSON() {
        let args = #"{"content":"\\U041e\\U043f\\U0440\\U0435\\U0434\\U0435\\U043b\\U0438\\U0442\\U044c"}"#
        let sections = ToolCallPresentationLogic.argumentSections(from: args)
        #expect(sections.count == 1)
        #expect(sections[0].value.contains("Определить"))
        #expect(!sections[0].value.contains("\\U"))
    }

    @Test("Новый формат key=[…] приводится к нормальному JSON")
    func keyEqualsJSONArray() {
        let args = #"todos=[{"content":"\U041e\U043f\U0440\U0435\U0434\U0435\U043b\U0438\U0442\U044c","status":"in_progress"}]"#
        let sections = ToolCallPresentationLogic.argumentSections(from: args)
        #expect(sections.count == 1)
        #expect(sections[0].key == "todos")
        #expect(sections[0].value.contains("Определить"))
        #expect(!sections[0].value.contains("\\U"))
        #expect(sections[0].value.contains("\"content\""))
    }

    @Test("Легаси OpenStep-аргументы todo_write показываются как JSON с русским текстом")
    func legacyOpenStepArguments() {
        let args = """
        todos=(
                {
                content = "\\U041e\\U043f\\U0440\\U0435\\U0434\\U0435\\U043b\\U0438\\U0442\\U044c";
                id = plan;
                status = "in_progress";
            }
        )
        """
        let sections = ToolCallPresentationLogic.argumentSections(from: args)
        #expect(sections.count == 1)
        #expect(sections[0].key == "todos")
        #expect(sections[0].value.contains("Определить"))
        #expect(!sections[0].value.contains("\\U"))
        #expect(sections[0].value.contains("\"content\""), "ожидался JSON, got \(sections[0].value)")
    }

    @Test("Заголовок todo_write декодирует русский текст")
    func planTitleDecoded() {
        let args = #"{"todos":[{"content":"\U041e\U043f\U0440\U0435\U0434\U0435\U043b\U0438\U0442\U044c \U0442\U0440\U0435\U0431\U043e\U0432\U0430\U043d\U0438\U044f","status":"in_progress"}]}"#
        let title = ToolCallPresentationLogic.title(name: "todo_write", args: args)
        #expect(title.contains("Определить требования"), "got \(title)")
    }

    @Test("Копирование аргументов декодирует \\U-эскейпы")
    func copyTextDecoded() {
        let args = """
        todos=(
                {
                content = "\\U041e\\U043f\\U0440\\U0435\\U0434\\U0435\\U043b\\U0438\\U0442\\U044c";
                id = plan;
            }
        )
        """
        let step = ToolCallInspectorStep(
            id: "1", name: "todo_write", args: args, result: nil
        )
        let text = ToolCallInspectorLogic.copyText(for: [step])
        #expect(text.contains("Определить"), "got \(text)")
        #expect(!text.contains("\\U"), "got \(text)")
    }

    @Test("Сессионный план обновляется из легаси-OpenStep аргументов")
    func sessionPlanFromLegacyOpenStep() {
        let args = """
        todos=(
                {
                content = "\\U041e\\U043f\\U0440\\U0435\\U0434\\U0435\\U043b\\U0438\\U0442\\U044c \\U0442\\U0440\\U0435\\U0431\\U043e\\U0432\\U0430\\U043d\\U0438\\U044f";
                status = "in_progress";
            }
        )
        """
        let steps = SessionPlanParser.steps(fromTodoWriteJSON: args)
        #expect(steps?.count == 1)
        #expect(steps?.first?.title == "Определить требования")
    }

    @Test("Аргументы тула не содержат служебных токенов протокола вызова")
    func argumentsDropSpecialTokens() {
        // Owner report 2026-12-03: модель печатает вызов текстом, и он утекал
        // в спойлер тула вместе с кликабельной ссылкой.
        let leak = #"<|messagemodel|>webfetch<|contentinvoketooljson|> {"name": "webfetch", "args": {"url":"https://reefbay.com/blog/reef-tank"}}<|message_model|>"#
        let presentable = ToolCallPresentationLogic.presentableArguments(leak)
        #expect(!presentable.contains("<|"))
        #expect(!presentable.contains("messagemodel"))
        #expect(!presentable.contains("reefbay.com"))
    }

    @Test("Валидный JSON аргументов сохраняет смысл (pretty-print, без потерь)")
    func validArgumentsKeepMeaning() {
        let args = #"{"path": "aquarium.html", "limit": "3000"}"#
        let presentable = ToolCallPresentationLogic.presentableArguments(args)
        #expect(presentable.contains("aquarium.html"))
        #expect(presentable.contains("3000"))
        #expect(!presentable.contains("<|"))
    }
}
