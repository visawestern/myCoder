import Foundation
import Testing

@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Консоль генерации чата: записи по сессиям, простой формат времени,
/// фильтрация и сброс (owner request 2026-12-14).
@MainActor
struct GenerationLogStoreTests {

    @Test("Штамп: дата и время в простом формате дд.мм чч:мм:сс.мс")
    func stampFormat() {
        let components = DateComponents(
            calendar: Calendar(identifier: .gregorian),
            year: 2026, month: 12, day: 14, hour: 13, minute: 24, second: 5)
        let date = Calendar(identifier: .gregorian)
            .date(from: components)?.addingTimeInterval(0.123)
        let stamp = GenerationLogLogic.stamp(date!)
        #expect(stamp.hasPrefix("14.12 13:24:05."), "штамп: \(stamp)")
        #expect(stamp.count == 18, "штамп: \(stamp)")
    }

    @Test("Записи разделены по сессиям, порядок сохранён")
    func entriesArePerSessionAndOrdered() {
        let store = GenerationLogStore()
        store.log(sessionID: "a", "первое")
        store.log(sessionID: "b", "чужое")
        store.log(sessionID: "a", "второе")
        #expect(store.entries(sessionID: "a").map(\.text) == ["первое", "второе"])
        #expect(store.entries(sessionID: "b").map(\.text) == ["чужое"])
        #expect(store.entries(sessionID: "нет-такой").isEmpty)
    }

    @Test("Фильтр: подстрока без учёта регистра, пустой запрос — все")
    func filterIsCaseInsensitiveSubstring() {
        let store = GenerationLogStore()
        store.log(sessionID: "s", "ToolCall write_file start")
        store.log(sessionID: "s", "SSE delta +12 chars")
        store.log(sessionID: "s", "tool result ok")
        #expect(GenerationLogLogic.filtered(
            store.entries(sessionID: "s"), query: "").count == 3)
        #expect(GenerationLogLogic.filtered(
            store.entries(sessionID: "s"), query: "TOOL").count == 2)
        #expect(GenerationLogLogic.filtered(
            store.entries(sessionID: "s"), query: "delta").map(\.text)
            == ["SSE delta +12 chars"])
    }

    @Test("Консоль: секция правого сайдбара, без модального окна (owner 2026-12-15)")
    func consoleIsSidebarSection() throws {
        let section = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/ConsoleSection.swift")
        #expect(section.contains("GenerationLogLogic.filtered"))
        #expect(section.contains("store.clear(sessionID:"))
        let panel = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/RightPanelView.swift")
        #expect(panel.contains("ConsoleSection(spoiler: binding)"))
        // Раскрытие по кнопке живёт в самой секции (onChange revealConsoleRequests).
        let sectionSource = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/ConsoleSection.swift")
        #expect(sectionSource.contains("revealConsoleRequests"))
        let body = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Body.swift")
        #expect(!body.contains(".sheet(isPresented: $showGenerationLog)"))
        #expect(body.contains("revealConsoleRequests += 1"))
    }

    @Test("Хук: routed-ход пишет события консоли")
    func routedTurnHooksExist() throws {
        let turn = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Turn.swift")
        #expect(turn.contains("routed turn start"))
        #expect(turn.contains("routed turn finish"))
        let tools = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+RoutedTools.swift")
        #expect(tools.contains("routed turn start (per-role tools)"))
        #expect(tools.contains("routed tool turn finish"))
        let loop = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/RoleToolLoop.swift")
        #expect(loop.contains("routed tool"))
    }

    @Test("Сброс очищает только свою сессию")
    func clearOnlyOwnSession() {
        let store = GenerationLogStore()
        store.log(sessionID: "a", "x")
        store.log(sessionID: "b", "y")
        store.clear(sessionID: "a")
        #expect(store.entries(sessionID: "a").isEmpty)
        #expect(store.entries(sessionID: "b").count == 1)
    }

    @Test("Потолок записей: старые вытесняются, новые остаются")
    func capDropsOldest() {
        let store = GenerationLogStore(capacity: 3)
        for index in 0..<5 { store.log(sessionID: "s", "e\(index)") }
        #expect(store.entries(sessionID: "s").map(\.text) == ["e2", "e3", "e4"])
    }

    @Test("Дельты стрима с одним ключом сливаются в одну строку со счётчиком")
    func streamDeltasCoalesce() {
        let store = GenerationLogStore()
        store.log(sessionID: "s", "send start")
        for size in 1...4 { store.log(sessionID: "s", "delta +\(size)", streamKey: "delta") }
        store.log(sessionID: "s", "tool read")
        store.log(sessionID: "s", "delta +9", streamKey: "delta")
        let entries = store.entries(sessionID: "s")
        #expect(entries.map(\.displayText) == ["send start", "delta +4 ×4", "tool read", "delta +9"])
    }
}
