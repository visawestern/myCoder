import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 1.5: реестр доказательств работы по пунктам плана.
@Suite("Реестр доказательств пунктов плана (книга, п. 1.5)")
struct PlanEvidenceLedgerTests {

    private func makeLedger() -> PlanEvidenceLedger { PlanEvidenceLedger() }

    @Test("Вызов до in_progress не считается доказательством")
    func callBeforeInProgressDoesNotCount() {
        let ledger = makeLedger()
        let start = Date(timeIntervalSince1970: 1_000)
        ledger.record(sessionID: "s1", tool: "read_file", now: start)
        ledger.markInProgress(sessionID: "s1", todoID: "1", now: start.addingTimeInterval(10))
        #expect(!ledger.hasEvidence(sessionID: "s1", todoID: "1"))
        ledger.record(sessionID: "s1", tool: "write_file", now: start.addingTimeInterval(20))
        #expect(ledger.hasEvidence(sessionID: "s1", todoID: "1"))
    }

    @Test("Без перевода в in_progress окно считается от начала сессии")
    func fallsBackToSessionStart() {
        let ledger = makeLedger()
        let start = Date(timeIntervalSince1970: 1_000)
        ledger.record(sessionID: "s1", tool: "grep", now: start)
        #expect(ledger.hasEvidence(sessionID: "s1", todoID: "fresh"))
    }

    @Test("Возврат в pending закрывает окно, новый in_progress открывает заново")
    func pendingClearsWindow() {
        let ledger = makeLedger()
        let start = Date(timeIntervalSince1970: 1_000)
        ledger.record(sessionID: "s1", tool: "read_file", now: start)
        ledger.markInProgress(sessionID: "s1", todoID: "1", now: start.addingTimeInterval(5))
        ledger.clearInProgress(sessionID: "s1", todoID: "1")
        ledger.markInProgress(sessionID: "s1", todoID: "1", now: start.addingTimeInterval(10))
        #expect(!ledger.hasEvidence(sessionID: "s1", todoID: "1"))
    }

    @Test("Скриншот браузера учитывается только для browser_fetch с screenshot")
    func browserScreenshot() {
        let ledger = makeLedger()
        let start = Date(timeIntervalSince1970: 1_000)
        ledger.record(sessionID: "s1", tool: "browser_fetch", hasScreenshot: false, now: start)
        #expect(!ledger.hasBrowserScreenshot(sessionID: "s1", todoID: "b"))
        ledger.record(sessionID: "s1", tool: "browser_fetch", hasScreenshot: true, now: start.addingTimeInterval(1))
        #expect(ledger.hasBrowserScreenshot(sessionID: "s1", todoID: "b"))
        // Другой инструмент скриншотом не считается.
        let other = makeLedger()
        other.record(sessionID: "s1", tool: "read_file", hasScreenshot: true, now: start)
        #expect(!other.hasBrowserScreenshot(sessionID: "s1", todoID: "b"))
    }

    @Test("Сессии изолированы, пустой id не пишется")
    func sessionsIsolated() {
        let ledger = makeLedger()
        ledger.record(sessionID: "s1", tool: "read_file")
        ledger.record(sessionID: "", tool: "read_file")
        #expect(ledger.hasEvidence(sessionID: "s1", todoID: "1"))
        #expect(!ledger.hasEvidence(sessionID: "s2", todoID: "1"))
        #expect(!ledger.hasEvidence(sessionID: "", todoID: "1"))
    }

    @Test("reset очищает записи по сессии и всё состояние")
    func resetClears() {
        let ledger = makeLedger()
        let start = Date(timeIntervalSince1970: 1_000)
        ledger.record(sessionID: "s1", tool: "read_file", now: start)
        ledger.markInProgress(sessionID: "s1", todoID: "1", now: start)
        ledger.record(sessionID: "s2", tool: "read_file", now: start)
        ledger.markInProgress(sessionID: "s2", todoID: "2", now: start)
        ledger.reset(sessionID: "s1")
        #expect(!ledger.hasEvidence(sessionID: "s1", todoID: "1"))
        #expect(ledger.hasEvidence(sessionID: "s2", todoID: "2"), "чужая сессия не тронута")
        ledger.reset()
        #expect(!ledger.hasEvidence(sessionID: "s2", todoID: "2"))
    }
}
