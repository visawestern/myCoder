import Testing
import AppKit
import ApplicationServices
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Мост доступности (`AppAccessibilityBridge`) завязан на живое окно и
/// AX-атрибуты, поэтому его матчинг вынесен в чистую функцию над готовыми
/// `Entry`. Значения атрибутов в тестах не запрашиваются — элемент нужен
/// только как «ручка» для последующего действия.
@Suite("Матчинг AX-элементов")
struct AppAccessibilityMatcherTests {

    private func makeEntry(path: String, role: String = "", title: String = "",
                       description: String = "", identifier: String = "",
                       value: String = "") -> AppAccessibilityMatcher.Entry {
        AppAccessibilityMatcher.Entry(
            element: AXUIElementCreateSystemWide(),
            path: path,
            index: 0,
            role: role,
            title: title,
            description: description,
            identifier: identifier,
            value: value,
            enabled: true,
            children: 0
        )
    }

    @Test("Пустой params ничего не находит")
    func emptyParamsNoMatch() {
        let entries = [makeEntry(path: "0", title: "myCoder")]
        #expect(AppAccessibilityMatcher.match(params: [:], entries: entries) == nil)
    }

    @Test("path — забота моста: чистый матчер по нему не матчит, остальные ключи работают")
    func pathIsHandledByBridge() {
        let entries = [makeEntry(path: "0", title: "Отправить", identifier: "ax.send")]
        // Нет окна — разрешить «0.0.1» нечем, но остальные ключи по-прежнему матчат.
        #expect(AppAccessibilityMatcher.match(params: ["path": "", "title": "Отправить"],
                                             entries: entries)?.path == "0")
        #expect(AppAccessibilityMatcher.match(params: ["path": "0.0.1"],
                                              entries: entries) == nil)
    }

    @Test("index находит элемент Int и строкой")
    func indexAsIntAndString() {
        let entries = [makeEntry(path: "0"), makeEntry(path: "0.1"), makeEntry(path: "0.2")]
        #expect(AppAccessibilityMatcher.match(params: ["index": 1], entries: entries)?.path == "0.1")
        #expect(AppAccessibilityMatcher.match(params: ["index": "2"], entries: entries)?.path == "0.2")
    }

    @Test("index вне диапазона не матчится")
    func indexOutOfRange() {
        let entries = [makeEntry(path: "0"), makeEntry(path: "0.1")]
        #expect(AppAccessibilityMatcher.match(params: ["index": 5], entries: entries) == nil)
        #expect(AppAccessibilityMatcher.match(params: ["index": -1], entries: entries) == nil)
        #expect(AppAccessibilityMatcher.match(params: ["index": "abc"], entries: entries) == nil)
        #expect(AppAccessibilityMatcher.match(params: ["index": 3.5], entries: entries) == nil)
        #expect(AppAccessibilityMatcher.match(params: ["index": true], entries: entries) == nil)
    }

    @Test("identifier: точное совпадение важнее подстроки")
    func identifierExactBeforeSubstring() {
        let entries = [
            makeEntry(path: "0", identifier: "ax.send.message"),
            makeEntry(path: "0.1", identifier: "ax.send")
        ]
        let hit = AppAccessibilityMatcher.match(params: ["identifier": "ax.send"], entries: entries)
        #expect(hit?.path == "0.1")
    }

    @Test("identifier без совпадения падает в nil")
    func identifierMiss() {
        let entries = [makeEntry(path: "0", identifier: "ax.send")]
        #expect(AppAccessibilityMatcher.match(params: ["identifier": "zzz"], entries: entries) == nil)
    }

    @Test("role фильтрует identifier-хит")
    func identifierRoleFilter() {
        let entries = [
            makeEntry(path: "0", role: "AXButton", identifier: "ax.send"),
            makeEntry(path: "0.1", role: "AXTextField", identifier: "ax.send")
        ]
        let hit = AppAccessibilityMatcher.match(params: ["identifier": "ax.send", "role": "AXTextField"],
                                                entries: entries)
        #expect(hit?.path == "0.1")
    }

    @Test("Пустой role не фильтрует")
    func emptyRoleMatchesAll() {
        let entries = [makeEntry(path: "0", role: "AXButton", identifier: "ax.send")]
        #expect(AppAccessibilityMatcher.match(params: ["identifier": "ax.send", "role": ""],
                                             entries: entries)?.path == "0")
    }

    @Test("Неизвестная role не матчит никого")
    func unknownRoleMatchesNone() {
        let entries = [makeEntry(path: "0", role: "AXButton", identifier: "ax.send")]
        #expect(AppAccessibilityMatcher.match(params: ["identifier": "ax.send", "role": "AXMenu"],
                                              entries: entries) == nil)
    }

    @Test("title матчится по title и по description")
    func titleExactOrDescription() {
        let entries = [
            makeEntry(path: "0", title: "Отправить"),
            makeEntry(path: "0.1", description: "Копировать ссылку")
        ]
        #expect(AppAccessibilityMatcher.match(params: ["title": "Отправить"], entries: entries)?.path == "0")
        #expect(AppAccessibilityMatcher.match(params: ["title": "Копировать ссылку"], entries: entries)?.path == "0.1")
    }

    @Test("title без учёта регистра — второй шанс")
    func titleCaseInsensitiveFallback() {
        let entries = [makeEntry(path: "0", title: "Отправить сообщение")]
        #expect(AppAccessibilityMatcher.match(params: ["title": "ОТПРАВИТЬ"], entries: entries)?.path == "0")
        #expect(AppAccessibilityMatcher.match(params: ["title": "ОТПРАВИТЬ"], entries: entries) != nil)
        #expect(AppAccessibilityMatcher.match(params: ["title": "нет"], entries: entries) == nil)
    }

    @Test("title и identifier вместе: identifier проверяется первым")
    func identifierPriorityOverTitle() {
        let entries = [
            makeEntry(path: "0", title: "Искать"),
            makeEntry(path: "0.1", identifier: "ax.search")
        ]
        let hit = AppAccessibilityMatcher.match(
            params: ["title": "Искать", "identifier": "ax.search"], entries: entries
        )
        #expect(hit?.path == "0.1")
    }

    @Test("Пустой entries даёт nil при любых params")
    func emptyEntries() {
        #expect(AppAccessibilityMatcher.match(params: ["title": "x"], entries: []) == nil)
        #expect(AppAccessibilityMatcher.match(params: ["index": 0], entries: []) == nil)
        #expect(AppAccessibilityMatcher.match(params: ["identifier": "x"], entries: []) == nil)
    }
}