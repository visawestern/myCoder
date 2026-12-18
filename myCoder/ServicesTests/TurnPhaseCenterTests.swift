import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 4.3: центр фазы хода — единый источник подписи
/// индикатора по сессии.
@MainActor
@Suite("Центр фазы хода")
struct TurnPhaseCenterTests {

    @Test("Фаза хранится по сессии, подпись идёт из неё")
    func storesPhasePerSession() {
        let center = TurnPhaseCenter()
        center.set(.executingTool(tool: "grep"), sessionID: "s1")
        #expect(center.phase(for: "s1") == .executingTool(tool: "grep"))
        #expect(center.label(for: "s1")?.contains("grep") == true)
        #expect(center.phase(for: "s2") == nil)
        center.set(.finished, sessionID: "s1")
        #expect(center.label(for: "s1") == nil, "у терминальной фазы подписи нет")
        center.set(.requesting, sessionID: nil)
        center.set(.requesting, sessionID: "")
        #expect(center.phases.count == 1, "без сессии фаза не пишется")
    }

    @Test("Две сессии независимы, неизвестная пуста, reset очищает")
    func sessionsAreIndependent() {
        let center = TurnPhaseCenter()
        center.set(.requesting, sessionID: "a")
        center.set(.executingTool(tool: "grep"), sessionID: "b")
        #expect(center.phase(for: "a") == .requesting)
        #expect(center.phase(for: "b") == .executingTool(tool: "grep"))
        #expect(center.label(for: "unknown") == nil)
        center.reset()
        #expect(center.phases.isEmpty)
    }
}
