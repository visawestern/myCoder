import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Живой дефект 2026-11-09: DSML-вызовы исполнялись (tool-call части с
/// результатами были), но сырой `<｜DSML｜ calls>…` оставался в тексте ответа
/// вместе с «⏳ Running tools...». Вызов должен жить в tool-call части, а не
/// в пузыре.
@MainActor
@Suite("Чистка протокола вызовов из текста")
struct ToolProtocolStrippingTests {

    private let dsmlBlock = """
    <｜DSML｜ calls>
    <｜DSML｜ invoke name="read_file">
    <｜DSML｜ parameter name="path" string="true">a.swift</｜DSML｜ parameter>
    </｜DSML｜ invoke>
    <｜DSML｜ invoke name="grep">
    <｜DSML｜ parameter name="pattern" string="true">foo</｜DSML｜ parameter>
    </｜DSML｜ invoke>
    </｜DSML｜ calls>
    """

    @Test("голый pretty-JSON write-вызов с кавычками в content вырезается из пузыря целиком")
    func stripsSalvagedBareWrite() {
        let text = """
        Step 1: write the scene:
        {
          "name": "write_file",
          "args": {
            "path": "aquarium_scene.js",
            "content": "// === SCENE ===
        let s = "hi";
        "
          }
        }
        After the call.
        """
        let visible = ToolProtocolStripping.visibleText(from: text)
        #expect(!visible.contains("aquarium_scene.js"))
        #expect(!visible.contains("\"content\""))
        #expect(visible.contains("Step 1: write the scene:"))
        #expect(visible.contains("After the call."))
    }

    @Test("обычный JSON с неизвестным именем в прозе не вырезается")
    func legitJSONKept() {
        let text = "Ответ: {\"name\": \"example\", \"value\": 42}"
        #expect(ToolProtocolStripping.visibleText(from: text) == text)
    }

    @Test("DSML-блок удаляется, проза остаётся")
    func stripsDSMLBlock() {
        let text = "Пути не сработали — пробую полные пути.\n\n\(dsmlBlock)"
        let visible = ToolProtocolStripping.visibleText(from: text)
        #expect(visible == "Пути не сработали — пробую полные пути.")
        #expect(!visible.contains("DSML"))
    }

    @Test("ASCII-скобки |DSML| тоже удаляются")
    func stripsASCIIDSML() {
        let text = """
        Ответ.
        <|DSML| invoke name="list_dir">
        <|DSML| parameter name="path">.</|DSML| parameter>
        </|DSML| invoke>
        """
        #expect(ToolProtocolStripping.visibleText(from: text) == "Ответ.")
    }

    @Test("Несколько invoke в одном блоке удаляются все")
    func stripsAllInvokes() {
        let visible = ToolProtocolStripping.visibleText(from: dsmlBlock)
        #expect(visible.isEmpty)
        #expect(!visible.contains("invoke"))
    }

    @Test("```tool fence удаляется")
    func stripsToolFence() {
        let text = "Сейчас прочитаю.\n```tool\n{\"name\": \"read_file\", \"args\": {\"path\": \"a\"}}\n```"
        #expect(ToolProtocolStripping.visibleText(from: text) == "Сейчас прочитаю.")
    }

    @Test("Anthropic function_calls удаляется")
    func stripsAnthropicCalls() {
        let text = """
        Проверяю.
        <function_calls>
        <invoke name="read_file"><parameter name="path">a.swift</parameter></invoke>
        </function_calls>
        """
        #expect(ToolProtocolStripping.visibleText(from: text) == "Проверяю.")
    }

    @Test("Одиночный self-closing function_call удаляется")
    func stripsSelfClosingFunctionCall() {
        let text = #"Готово. <function_call name="grep" arguments="{}" />"#
        #expect(ToolProtocolStripping.visibleText(from: text) == "Готово.")
    }

    @Test("Статус «⏳ Running tools...» исчезает")
    func stripsRunningToolsStatus() {
        let text = "Читаю файлы.\n\n⏳ Running tools..."
        #expect(ToolProtocolStripping.visibleText(from: text) == "Читаю файлы.")
    }

    @Test("Текст без протокола не меняется (кроме trim)")
    func keepsPlainText() {
        let text = "  Обычный ответ модели.\n\nВторой абзац.  "
        #expect(ToolProtocolStripping.visibleText(from: text) == "Обычный ответ модели.\n\nВторой абзац.")
    }

    @Test("containsToolProtocol отличает вызов от обычного текста")
    func detectsProtocol() {
        #expect(ToolProtocolStripping.containsToolProtocol(dsmlBlock))
        #expect(!ToolProtocolStripping.containsToolProtocol("просто ответ"))
    }

    @Test("displayParts: fallback-контент попадает в поток очищенным")
    func displayPartsSanitizesFallback() {
        let parts: [MessagePartContent] = [
            .toolCall(name: "read_file", args: "path=a.swift", result: "ok", callID: nil)
        ]
        let content = "Сейчас прочитаю.\n\n\(dsmlBlock)\n\n⏳ Running tools..."
        let display = MessageRowPartsLogic.displayParts(parts: parts, content: content)
        let texts = display.compactMap { part -> String? in
            if case .text(let value) = part { return value }
            return nil
        }
        #expect(texts == ["Сейчас прочитаю."])
    }

    @Test("appendAnswer: DSML не дублирует tool-call и не остаётся в ответе")
    func appendAnswerStripsProtocol() {
        let timeline: [MessagePartContent] = [
            .toolCall(name: "read_file", args: "path=a.swift", result: "ok", callID: nil)
        ]
        let parts = AssistantTurnPartsLogic.directTimelineParts(
            timeline: timeline,
            answer: "Прочитал.\n\n\(dsmlBlock)"
        )
        let texts = parts.compactMap { part -> String? in
            if case .text(let value) = part { return value }
            return nil
        }
        #expect(texts == ["Прочитал."])
        #expect(parts.filter { if case .toolCall = $0 { return true }; return false }.count == 1)
    }

    @Test("toolCallCount считает вызовы в сообщении")
    func countsToolCalls() {
        let message = Message(
            role: .assistant,
            content: "ответ",
            parts: [
                .reasoning("думаю"),
                .toolCall(name: "read_file", args: "path=a", result: "ok", callID: "1"),
                .toolCall(name: "grep", args: "pattern=b", result: "ok", callID: "2"),
                .text("ответ")
            ]
        )
        #expect(message.toolCallCount == 2)
    }

    // MARK: - Спец-токены протокола вызова (owner report 2026-12-03)

    @Test("messagemodel-обёртка с browserfetch не попадает в пузырь")
    func stripsSpecialTokenToolBlock() {
        // inkling-2-small печатает такой «вызов» прямо в текст ответа:
        // он дублирует tool-call спойлер и выглядит как мусор в чате.
        let leak = """
        The page loaded but the 3D scene appears nearly black — likely the \
        screenshot was taken before the first frame rendered.<|messagemodel|>browserfetch<|contentinvoketooljson|>{"name": "browserfetch", "args": {"url": "http://localhost:8123/aquarium.html", "screenshot": "true", "limit": "100"}}<|end_message|>
        """
        let visible = ToolProtocolStripping.visibleText(from: leak)
        #expect(!visible.contains("browserfetch"))
        #expect(!visible.contains("<|messagemodel|>"))
        #expect(!visible.contains("<|end_message|>"))
        #expect(visible.contains("The page loaded but the 3D scene appears nearly black"))
    }

    @Test("Одинокие спец-токены протокола удаляются, обрыв блока — тоже")
    func stripsOrphanSpecialTokens() {
        // Проза до открытия токена остаётся.
        #expect(ToolProtocolStripping.visibleText(from: "Готово.<|contentinvoketooljson|>Ещё.") == "Готово.Ещё.")
        // Незакрытый <|messagemodel|> — это оборванный стримом вызов: после
        // него нет прозы, всё остальное — полезная нагрузка вызова.
        #expect(ToolProtocolStripping.visibleText(from: "Готово.<|messagemodel|>\nЕщё текст.<|contentinvoketooljson|>") == "Готово.")
    }

    @Test("formatToolResults собирает несколько результатов в один блок")
    func formatsSingleResultsBlock() {
        let block = WebToolProtocolEmulator.formatToolResults([
            (name: "read_file", result: "A"),
            (name: "grep", result: "B")
        ])
        #expect(block.components(separatedBy: "```tool_result").count == 3)
        #expect(block.contains("\"name\": \"read_file\""))
        #expect(block.contains("\"name\": \"grep\""))
    }

    @Test("Токен-терминатор message_model (с подчёркиванием) тоже вычищается")
    func stripsUnderscoreTerminator() throws {
        // Реальный вид утечки (owner screenshot 2026-12-03): модель
        // закрывает вызов токеном <|message_model|>, а не <|end_message|>.
        let leak = """
        Собрал референсы. Теперь покажу визуальные варианты.<|messagemodel|>browserfetch<|contentinvoketooljson|> {"name": "browserfetch", "args": {"url":"https://reefbay.com/blog/reef-tank-aquascaping-7-styles","screenshot":"true","limit":1500}}<|message_model|>
        """
        let visible = ToolProtocolStripping.visibleText(from: leak)
        #expect(!visible.contains("messagemodel"))
        #expect(!visible.contains("browserfetch"))
        #expect(!visible.contains("message_model"))
        #expect(!visible.contains("reefbay.com"))
        #expect(visible.contains("Собрал референсы."))
    }

    @Test("Варианты токенов с лишними трубами тоже вычищаются")
    func stripsTokenPipeVariants() {
        // Owner screenshot 2026-12-03: модель печатает <|messagemodel||> и
        // <|contentinvoketooljson|>, а закрывает <|message_model|>.
        let leak = """
        Проект пуст.<|messagemodel||>todiread<|contentinvoketooljson|> {"name": "todiread", "args": {}}<|message_model|>
        """
        let visible = ToolProtocolStripping.visibleText(from: leak)
        #expect(!visible.contains("<|"))
        #expect(!visible.contains("messagemodel"))
        #expect(!visible.contains("todiread"))
        #expect(visible.contains("Проект пуст."))
    }

    @Test("Любой спец-токен вида <|name|> удаляется, проза остаётся")
    func stripsAnySpecialTokenShape() {
        #expect(ToolProtocolStripping.visibleText(from: "Готово.<|contentinvoketooljson|>Дальше.") == "Готово.Дальше.")
        #expect(ToolProtocolStripping.visibleText(from: "Готово.<|messagemodel||>Дальше.") == "Готово.")
    }

    @Test("Аргументы тула с вариантом токена не показывают мусор")
    func argumentsHandlePipeVariants() {
        let leak = #"<|messagemodel||>todiread<|contentinvoketooljson|> {"name": "todiread", "args": {}}"#
        #expect(!ToolCallPresentationLogic.presentableArguments(leak).contains("<|"))
    }

    @Test("Голые вызовы tool{json} без спец-токенов убираются")
    func stripsInlineToolCalls() {
        // Owner screenshot 2026-12-03: модель печатает вызовы просто как
        // `listdir{"name": "listdir", "args": {...}}todoread{...}` — без
        // спец-токенов и без fence. Раньше это вычищалось.
        let leak = #"listdir{"name": "listdir", "args": {"path": "."}}todoread{"name": "todoread", "args": {}}"#
        #expect(ToolProtocolStripping.visibleText(from: leak) == "")
    }

    @Test("Голый вызов среди прозы убирается, проза остаётся")
    func stripsInlineToolCallAmongProse() {
        let text = #"Проект пуст. listdir{"name": "listdir", "args": {"path": "."}} Дальше иду."#
        let visible = ToolProtocolStripping.visibleText(from: text)
        #expect(!visible.contains("listdir"))
        #expect(!visible.contains("\"name\""))
        #expect(visible.contains("Проект пуст."))
        #expect(visible.contains("Дальше иду."))
    }

    @Test("Вложенные args в голом вызове тоже убираются")
    func stripsNestedInlineToolCall() {
        let text = #"askuser{"name": "askuser", "args": {"questions": [{"question": "Q?", "options": ["a", "b"]}]}}"#
        #expect(ToolProtocolStripping.visibleText(from: text) == "")
    }

    @Test("Обычный код с фигурными скобками не трогается")
    func regularBracesSurvive() {
        let code = """
        func f() { return 1 }
        let dict = ["a": 1]
        """
        #expect(ToolProtocolStripping.visibleText(from: code) == code)
    }

    @Test("Аргументы тула с голым вызовом не показывают мусор")
    func argumentsDropInlineToolCall() {
        let leak = #"listdir{"name": "listdir", "args": {"path": "."}}"#
        #expect(!ToolCallPresentationLogic.presentableArguments(leak).contains("listdir"))
    }

    @Test("Незакрытый ```tool fence не рендерится код-блоком")
    func stripsUnclosedToolFence() {
        // Owner screenshot 2026-12-03: в сохранённом сообщении остался
        // незакрытый fence (стрим оборвался / чат сжат), и он рисовался
        // код-блоком «Tool» с сырым JSON внутри.
        let leak = """
        Отвечаю пользователю.
        ```tool
        {"name": "ask_user", "args": {"question": "Q?", "options": ["a", "b"]}}
        """
        let visible = ToolProtocolStripping.visibleText(from: leak)
        #expect(!visible.contains("```tool"))
        #expect(!visible.contains("ask_user"))
        #expect(visible.contains("Отвечаю пользователю."))
    }

    // MARK: - <tool_call> (owner screenshot 2026-12-05)

    @Test("Закрытый <tool_call> с JSON удаляется")
    func stripsClosedToolCallJSON() {
        let text = """
        Сейчас посмотрю проект.
        <tool_call>
        {"name": "list_dir", "args": {"path": "."}}
        {"name": "web_fetch", "args": {"url": "https://example.com/a", "limit": "12000"}}
        </tool_call>
        """
        #expect(ToolProtocolStripping.visibleText(from: text) == "Сейчас посмотрю проект.")
    }

    @Test("Закрытый <tool_call> с XML-аргументами удаляется")
    func stripsClosedToolCallXML() {
        let text = "Читаю.\n<tool_call>execute_command<arg_key>command</arg_key><arg_value>pwd</arg_value></tool_call>"
        #expect(ToolProtocolStripping.visibleText(from: text) == "Читаю.")
    }

    @Test("Незакрытый <tool_call> с несколькими JSON не остаётся в пузыре")
    func stripsUnclosedToolCallJSON() {
        // Реальный вид утечки (owner screenshot 2026-12-05): модель не
        // закрыла <tool_call>, JSON-вызовы исполнились отдельными спойлерами,
        // а сырой блок остался в тексте ответа.
        let leak = """
        Изучу сначала наш проект, затем перейду к новостям. Начну с обоих параллельно.<tool_call>
        {"name": "list_dir", "args": {"path": "."}}
        {"name": "web_fetch", "args": {"url": "https://thehackernews.com/2026/11/threatsday-250-rogue-extensions-10m.html", "limit": "12000"}}
        Wait for the result.
        """
        let visible = ToolProtocolStripping.visibleText(from: leak)
        #expect(!visible.contains("<tool_call>"))
        #expect(!visible.contains("\"name\""))
        #expect(!visible.contains("thehackernews.com"))
        #expect(visible.contains("Изучу сначала наш проект"))
    }

    @Test("Незакрытый <tool_call> с XML-аргументами удаляется")
    func stripsUnclosedToolCallXML() {
        let leak = "Запускаю.<tool_call>execute_command<arg_key>command</arg_key><arg_value>pwd</arg_value>"
        let visible = ToolProtocolStripping.visibleText(from: leak)
        #expect(!visible.contains("execute_command"))
        #expect(!visible.contains("arg_value"))
        #expect(visible.contains("Запускаю."))
    }

    @Test("Обычный текст без <tool_call> не меняется")
    func keepsProseWithoutToolCallTag() {
        let text = "Функция возвращает {\"name\": \"значение\"} без вызова."
        #expect(ToolProtocolStripping.visibleText(from: text) == text)
    }

    @Test("fence с JSON-вызовом не оставляет пустой CODE-блок")
    func fencedBareJSONLeavesNoEmptyBlock() {
        let leak = """
        Сначала посмотрю каталог.
        ```
        {"name": "list_dir", "args": {"path": "."}}
        ```
        После результата продолжу.
        """
        let visible = ToolProtocolStripping.visibleText(from: leak)
        #expect(!visible.contains("```"))
        #expect(!visible.contains("\"name\""))
        #expect(visible.contains("Сначала посмотрю каталог."))
        #expect(visible.contains("После результата продолжу."))
    }

    @Test("fence только с JSON-вызовом (без прозы) срезается целиком")
    func fenceOnlyToolJSONStrippedToEmpty() {
        let leak = """
        ```
        {"name": "list_dir", "args": {"path": "auditdeck"}}
        ```
        """
        #expect(ToolProtocolStripping.visibleText(from: leak) == "")
        #expect(MessageContentSanitizerLogic.sanitizedTextPart(leak) == nil)
    }

    @Test("одиночный fence-маркер без содержимого не рендерится")
    func loneFenceMarkerStripped() {
        #expect(ToolProtocolStripping.visibleText(from: "```") == "")
        #expect(ToolProtocolStripping.visibleText(from: "```\n\n```") == "")
        #expect(MessageContentSanitizerLogic.sanitizedTextPart("```") == nil)
    }

    @Test("голый JSON внутри прозы срезается, проза вокруг сохраняется")
    func bareJSONInsideProseStripped() {
        let leak = """
        Статья длиннее 12k символов — дочитываю её с увеличенным лимитом, чтобы увидеть раздел NGINX2Root.
        {"name": "web-search", "args": {"query": "nginx2root CVE-2026-123007 HTTP/2 flow control patch commit"}
        }
        """
        let visible = ToolProtocolStripping.visibleText(from: leak)
        #expect(!visible.contains("\"name\""))
        #expect(visible.contains("Статья длиннее"))
    }

    @Test("битый JSON вызова (args без скобки) всё равно срезается как вызов")
    func malformedBareJSONStripped() {
        // Live DB 2026-12-06: провайдер эмитит `"args": "query": "…"` без
        // открывающей скобки объекта аргументов — строгий JSON-парсер
        // такой объект не берёт, и он утекал в пузырь прозой.
        let leak = """
        Статья длиннее 12k символов — дочитываю её с увеличенным лимитом, чтобы увидеть раздел NGINX2Root.

        {"name": "web_search", "args": "query": "nginx2root CVE-2026-123007 HTTP/2 flow control patch commit"}
        }
        """
        let visible = ToolProtocolStripping.visibleText(from: leak)
        #expect(!visible.contains("\"name\""), "битый вызов утёк: \(visible.prefix(160))")
        #expect(!visible.contains("}"), "одинокая скобка осталась: \(visible.prefix(160))")
        #expect(visible.contains("Статья длиннее"))
    }

    @Test("одинокая закрывающая скобка отдельной частью не рендерится")
    func loneClosingBraceStripped() {
        // Live 2026-12-06: стрим порезал битый вызов на части, и `}` —
        // отдельной текстовой частью — отрисовывался пустым CODE-спойлером.
        #expect(ToolProtocolStripping.visibleText(from: "}") == "")
        #expect(ToolProtocolStripping.visibleText(from: "```\n}\n```") == "")
        #expect(MessageContentSanitizerLogic.sanitizedTextPart("}") == nil)
    }

    @Test("битый вызов без ключа args (owner screenshot 2026-12-07) срезается")
    func malformedCallWithoutArgsKeyStripped() {
        // Реальный вид утечки со скриншота: модель печатает вызов с дублем
        // имени и вложенным объектом аргументов вместо ключа "args".
        let fragments = [
            #"{"name": "readfile", {"limit": 60, "offset": "130"}, "name": "readfile", "path": "docs/EXPLITSBOOKRU.html"}"#,
            #"{"name": "readfile", {"limit": 99, "offset": "1"}, "name": "readfile", "path": ".smoke/book.js"}"#,
            #"{"name": "readfile", {"limit": 120, "offset": "1300"}, "name": "readfile", "path": "auditdeck/src/web.rs"}"#,
        ]
        for fragment in fragments {
            #expect(ToolProtocolStripping.visibleText(from: fragment) == "",
                    "фрагмент утёк в текст: \(fragment)")
        }
        let mixed = "Читаю файл.\n\n\(fragments[0])\n\nДальше."
        let visible = ToolProtocolStripping.visibleText(from: mixed)
        #expect(!visible.contains("\"name\""), "вызов остался: \(visible)")
        #expect(visible.contains("Читаю файл."))
        #expect(visible.contains("Дальше."))
    }

    @Test("обычный JSON с именем тула без признаков вызова не трогается")
    func plainJSONWithToolNameKept() {
        let text = #"Пример объекта: {"name": "readfile"} — так выглядит запись в каталоге."#
        #expect(ToolProtocolStripping.visibleText(from: text) == text)
    }

    @Test("вызовы вида name=\"tool\" {args} срезаются (owner screenshot 2026-12-07)")
    func namedBareToolCallsStripped() {
        let fragments = [
            #"name="readfile" {"path": "docs/POCROADMAP.md", "offset": 239, "limit": 80}"#,
            #"name="readfile" {"path": "tests/test_project_conventions.py", "offset": 231}"#,
            #"name="list_dir" {"path": "auditdeck/src"}"#,
        ]
        for fragment in fragments {
            #expect(ToolProtocolStripping.visibleText(from: fragment) == "",
                    "фрагмент утёк в текст: \(fragment)")
        }
        let mixed = "Читаю файл.\n\n\(fragments[0])\n\nДальше."
        let visible = ToolProtocolStripping.visibleText(from: mixed)
        #expect(!visible.contains("readfile"), "вызов остался: \(visible)")
        #expect(visible.contains("Читаю файл."))
        #expect(visible.contains("Дальше."))
        // Одиночный хвост аргументов отдельной частью — тоже утечка.
        #expect(ToolProtocolStripping.visibleText(from: #"{"limit": 30}"#) == "")
        #expect(MessageContentSanitizerLogic.sanitizedTextPart(#"{"limit": 30}"#) == nil)
    }

    @Test("fence с одиночным arg-объектом не становится CODE-спойлером")
    func fencedLoneArgObjectNotRendered() {
        let text = """
        До.
        ```json
        {"limit": 30}
        ```
        После.
        """
        let segments = MarkdownCodeSegmentLogic.segments(from: text)
        #expect(segments.allSatisfy { segment in
            if case .code = segment { return false }
            return true
        }, "сегменты: \(segments)")
        #expect(segments.contains(.prose("До.")))
        #expect(segments.contains(.prose("После.")))
        // Настоящий JSON с прочими ключами остаётся кодом.
        let legit = """
        ```json
        {"limit": 30, "total": 500, "items": []}
        ```
        """
        #expect(MarkdownCodeSegmentLogic.segments(from: legit).count == 1)
    }

    @Test("проза с name= без объекта аргументов не трогается")
    func namedBareNegativeCasesKept() {
        let text = #"Параметр name="readfile" означает чтение файла."#
        #expect(ToolProtocolStripping.visibleText(from: text) == text)
        let jsonProse = #"Ответ содержит {"path": "docs", "extra": 1} как пример."#
        #expect(ToolProtocolStripping.visibleText(from: jsonProse) == jsonProse)
    }

    @Test("MiniMax служебные токены вырезаются из видимого текста")
    func miniMaxTokensStripped() {
        // Live (MiniMax стримы): разделители ходов `]<]minimax[>[` текут в текст
        // и в reasoning — пользователь видит мусор в конце предложений.
        let text = "Проверю критерии.]<]minimax[>[\n]<]minimax[>[</content>\nСледующий абзац.]<]minimax[>[</command>]"
        let stripped = ToolProtocolStripping.stripMiniMaxTokens(text)
        #expect(!stripped.contains("minimax["))
        #expect(stripped.contains("Проверю критерии."))
        #expect(stripped.contains("Следующий абзац."))

        let plain = "Модель MiniMax M2.5 хорошо отвечает."
        #expect(ToolProtocolStripping.stripMiniMaxTokens(plain) == plain)
    }

    @Test("MiniMax токены не доходят до пузыря через санитайзер")
    func miniMaxTokensStrippedFromBubble() {
        let text = "Готово.]<]minimax[>[\n]<]minimax[>[</content>\n2. [Пользователь] вопрос"
        let visible = MessageContentSanitizerLogic.sanitizedForDisplay(text)
        #expect(!visible.contains("minimax["))
        #expect(visible.contains("Готово."))
    }

    @Test("настоящий код в fence сохраняется")
    func realCodeFenceKept() {
        let text = """
        Пример:
        ```swift
        let x = 1
        print(x)
        ```
        """
        let visible = ToolProtocolStripping.visibleText(from: text)
        #expect(visible.contains("```swift"))
        #expect(visible.contains("let x = 1"))
    }
}

/// Hunyuan A13B печатает `<tool_calls>[{"name": …, "arguments": …}]</tool_calls>`
/// (vLLM hunyuan_a13b / Tencent hunyuan_tool_parser.py). Блок должен уйти в
/// tool-call спойлеры целиком — включая незакрытый и обрезанный поток.
@Suite("Hunyuan A13B — <tool_calls> массив")
struct HunyuanToolCallsStrippingTests {

    @Test("парный блок <tool_calls>…</tool_calls> удаляется, проза остаётся")
    func stripsPairedBlock() {
        let text = "Сейчас прочитаю.\n<tool_calls>[{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.md\"}}]</tool_calls>"
        #expect(ToolProtocolStripping.visibleText(from: text) == "Сейчас прочитаю.")
    }

    @Test("незакрытый блок с завершённым массивом: проза после сохраняется")
    func stripsUnclosedBlockKeepsProse() {
        let text = "Читаю.\n<tool_calls>[{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.md\"}}]\nПосле — расскажу."
        let visible = ToolProtocolStripping.visibleText(from: text)
        #expect(!visible.contains("tool_calls"))
        #expect(!visible.contains("\"name\""))
        #expect(visible.contains("После — расскажу."))
    }

    @Test("обрезанный массив не оставляет JSON в пузыре")
    func truncatedPayloadHidden() {
        let text = "Читаю.\n<tool_calls>[{\"name\": \"read_file\", \"arguments\": {\"path\": \"a"
        let visible = ToolProtocolStripping.visibleText(from: text)
        #expect(!visible.contains("\"name\""))
        #expect(!visible.contains("read_file"))
        #expect(visible.contains("Читаю."))
    }
}
