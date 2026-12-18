import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Реестр доказательств пунктов плана (книга, п. 1.5)")
struct PlanEvidenceLedgerTests {
    private let active = PlanEvidenceItem(id: "1", title: "Write Auth.swift", status: "in_progress")

    @Test("Никаких доказательств задним числом без активного пункта")
    func noSessionFallback() {
        let ledger = PlanEvidenceLedger()
        #expect(ledger.windows(sessionID: "s").isEmpty)
        ledger.synchronize(sessionID: "s", items: [active])
        #expect(!ledger.hasEvidence(sessionID: "s", todoID: active.id, title: active.title))
    }

    @Test("Запоздалый результат от предыдущего запуска не засчитывается")
    func reopenedWindow() throws {
        let ledger = PlanEvidenceLedger()
        ledger.synchronize(sessionID: "s", items: [active])
        let before = try #require(ledger.windows(sessionID: "s").first)
        ledger.synchronize(sessionID: "s", items: [])
        ledger.synchronize(sessionID: "s", items: [active])
        ledger.record(sessionID: "s", window: before, tool: "write_file")
        #expect(!ledger.hasEvidence(sessionID: "s", todoID: active.id, title: active.title))
        let after = try #require(ledger.windows(sessionID: "s").first)
        ledger.record(sessionID: "s", window: after, tool: "write_file")
        ledger.synchronize(sessionID: "s", items: [active])
        #expect(ledger.hasEvidence(sessionID: "s", todoID: active.id, title: active.title))
        #expect(!ledger.hasEvidence(sessionID: "s", todoID: active.id, title: "another"))
    }

    @Test("Для проверки браузера требуется настоящий снимок именно от browser_fetch")
    func browserScreenshot() throws {
        let ledger = PlanEvidenceLedger()
        let browser = PlanEvidenceItem(id: "b", title: "Browser verification", status: "in_progress")
        ledger.synchronize(sessionID: "s", items: [browser])
        let window = try #require(ledger.windows(sessionID: "s").first)
        ledger.record(sessionID: "s", window: window, tool: "read_file", hasScreenshot: true)
        ledger.record(sessionID: "s", window: window, tool: "browser_fetch")
        #expect(!ledger.hasEvidence(sessionID: "s", todoID: "b", title: browser.title, screenshot: true))
        ledger.record(sessionID: "s", window: window, tool: "browser_fetch", hasScreenshot: true)
        #expect(ledger.hasEvidence(sessionID: "s", todoID: "b", title: browser.title, screenshot: true))
    }

    @Test("Сессии изолированы, пустой id и сброс не оставляют доказательств")
    func sessionsIsolated() throws {
        let ledger = PlanEvidenceLedger()
        for session in ["s1", "s2", ""] {
            ledger.synchronize(sessionID: session, items: [active])
        }
        #expect(ledger.windows(sessionID: "").isEmpty)
        let first = try #require(ledger.windows(sessionID: "s1").first)
        ledger.record(sessionID: "s1", window: first, tool: "write_file")
        ledger.record(sessionID: "s2", window: first, tool: "write_file")
        #expect(ledger.hasEvidence(sessionID: "s1", todoID: active.id, title: active.title))
        #expect(!ledger.hasEvidence(sessionID: "s2", todoID: active.id, title: active.title))
        ledger.reset(sessionID: "s1")
        #expect(ledger.windows(sessionID: "s1").isEmpty)
        #expect(!ledger.windows(sessionID: "s2").isEmpty)
        ledger.reset()
        #expect(ledger.windows(sessionID: "s2").isEmpty)
    }

    @Test("Неоднозначная работа и команда с ошибкой не закрывают задачи")
    func ambiguousOrFailed() throws {
        let work = try #require(PlanWorkMatch(tool: .runCommand, arguments: ["command": "swift test"],
                                               result: "passed\n(exit 0)", screenshot: false))
        let targets = [PlanEvidenceLedger.Window(itemID: "a", title: "Run tests"),
                       PlanEvidenceLedger.Window(itemID: "b", title: "Run tests")]
        #expect(work.uniqueTarget(in: targets) == nil)
        #expect(work.uniqueTarget(in: [targets[0]]) == targets[0])
        #expect(PlanWorkMatch(tool: .runCommand, arguments: ["command": "swift test"],
                              result: "failed\n(exit 1)", screenshot: false) == nil)
    }
}
