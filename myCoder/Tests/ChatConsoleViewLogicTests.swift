import Testing
import Foundation
@testable import myCoder

/// Книга, п. 7.2: чипы-фильтры консоли по виду строки и метка
/// «до перезапуска» над строками прошлых запусков.
@MainActor
@Suite("Консоль чата: чипы и метка прошлого запуска")
struct ChatConsoleViewLogicTests {

    /// - Input: тексты и признак прошлого запуска. - Output: записи консоли.
    /// - What: фабрика записей для тестов. - Dependencies: `GenerationLogEntry`.
    private func entries(_ texts: [String], previous: Int = 0) -> [GenerationLogEntry] {
        texts.enumerated().map { index, text in
            GenerationLogEntry(date: Date(), text: text, fromPreviousRun: index < previous)
        }
    }

    private let sample = [
        "→ request #1",
        "← reply #1 finish=stop",
        "⚙︎ call write_file path=a.html",
        "✓ write_file → 20 B",
        "⚠︎ Ошибка запроса: HTTP 429",
        "✗ turn failed",
        "ctx stage: Подбираю скиллы"
    ]

    @Test("без чипов видны все строки")
    func noChipsShowsAll() {
        let all = entries(sample)
        #expect(ChatConsoleViewLogic.filtered(all, query: "", kinds: []).map(\.text) == sample)
    }

    @Test("чипы фильтруют по виду строки")
    func chipsFilterByKind() {
        let all = entries(sample)
        #expect(ChatConsoleViewLogic.filtered(all, query: "", kinds: [.error]).map(\.text) == ["✗ turn failed"])
        #expect(ChatConsoleViewLogic.filtered(all, query: "", kinds: [.request, .reply]).map(\.text)
                == ["→ request #1", "← reply #1 finish=stop"])
        #expect(ChatConsoleViewLogic.filtered(all, query: "", kinds: [.tool]).map(\.text)
                == ["⚙︎ call write_file path=a.html", "✓ write_file → 20 B"])
        #expect(ChatConsoleViewLogic.filtered(all, query: "", kinds: [.warning]).map(\.text)
                == ["⚠︎ Ошибка запроса: HTTP 429"])
    }

    @Test("чипы и grep работают вместе")
    func chipsAndQuery() {
        let all = entries(sample)
        let result = ChatConsoleViewLogic.filtered(all, query: "write_file", kinds: [.tool, .error])
        #expect(result.map(\.text) == ["⚙︎ call write_file path=a.html", "✓ write_file → 20 B"])
    }

    @Test("у каждого чипа своя подпись, обычные строки чипа не имеют")
    func chipTitles() {
        let kinds = ChatConsoleViewLogic.filterKinds
        #expect(kinds == [.request, .reply, .tool, .warning, .error])
        #expect(Set(kinds.map(ChatConsoleViewLogic.chipTitle)).count == kinds.count)
    }

    @Test("строки прошлого запуска идут под меткой «до перезапуска», затем метка текущего")
    func previousRunMarker() {
        let rows = ChatConsoleViewLogic.rows(entries(["→ old", "← old", "→ new"], previous: 2))
        #expect(rows.count == 5)
        #expect(rows[0] == .marker(.previousRun))
        #expect(rows[3] == .marker(.currentRun))
        #expect(Set(rows.map(\.id)).count == rows.count, "id строк списка уникальны")
        #expect(ChatConsoleMarker.previousRun.text.contains(L.t("before restart")))
    }

    @Test("без истории меток нет; только история — одна метка сверху")
    func markersOnlyWhenNeeded() {
        let live = ChatConsoleViewLogic.rows(entries(["→ a", "← b"]))
        #expect(!live.contains { if case .marker = $0 { return true } else { return false } })
        let history = ChatConsoleViewLogic.rows(entries(["→ a", "← b"], previous: 2))
        #expect(history.first == .marker(.previousRun))
        #expect(history.filter { if case .marker = $0 { return true } else { return false } }.count == 1)
    }

    @Test("Статус-строка: ошибка важнее фазы, фаза важнее простоя")
    func statusLinePriority() {
        let retry = ChatConsoleViewLogic.statusLine(
            phase: "streaming…", retryStatus: "⚠︎ HTTP 429",
            isStreaming: true, isAwaitingApproval: false)
        #expect(retry == ChatConsoleViewLogic.StatusLine(text: "⚠︎ HTTP 429", tone: .waiting))
        let phase = ChatConsoleViewLogic.statusLine(
            phase: "streaming…", retryStatus: nil,
            isStreaming: true, isAwaitingApproval: false)
        #expect(phase.tone == .ok)
        let approval = ChatConsoleViewLogic.statusLine(
            phase: "waiting for approval: x", retryStatus: nil,
            isStreaming: true, isAwaitingApproval: true)
        #expect(approval.tone == .waiting, "ожидание одобрения не «работа идёт»")
        let idle = ChatConsoleViewLogic.statusLine(
            phase: nil, retryStatus: nil, isStreaming: false, isAwaitingApproval: false)
        #expect(idle.tone == .idle)
    }
}
