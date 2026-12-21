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

    @Test("Warnings and Tools include current and restored unmarked host results")
    func filtersUnmarkedHostResults() {
        let warning = "Incomplete tool JSON. No calls executed."
        let write = "write_file bytes=123"
        let all = entries([warning, write, warning, write], previous: 2)
        let warnings = ChatConsoleViewLogic.filtered(all, query: "", kinds: [.warning])
        let tools = ChatConsoleViewLogic.filtered(all, query: "", kinds: [.tool])
        #expect(warnings.map(\.text) == [warning, warning])
        #expect(tools.map(\.text) == [write, write])
        #expect(warnings.map(\.fromPreviousRun) == [true, false])
        #expect(tools.map(\.fromPreviousRun) == [true, false])
    }

    @Test("Exact unmarked forms do not replace existing marker precedence or match lookalike prose")
    func plainHostFormatsDoNotOverrideMarkersOrProse() {
        let warning = "Incomplete tool JSON. No calls executed."
        #expect(ChatConsoleLineKind.of("→ " + warning) == .request)
        #expect(ChatConsoleLineKind.of("✗ write_file bytes=123") == .error)
        #expect(ChatConsoleLineKind.of("⚠︎ write_file bytes=123") == .warning)
        #expect(ChatConsoleLineKind.of("legacy error text") == .error)
        #expect(ChatConsoleLineKind.of("write_file bytes=0") == .tool)
        let unrelated = ["example: " + warning, "write_file bytes=", "write_file bytes=12 more",
                         "write_file bytes=-1", "write_file bytes=۱۲", "notes about write_file bytes=12"]
        #expect(unrelated.allSatisfy { ChatConsoleLineKind.of($0) == .normal })
    }

    @Test("чипы и grep работают вместе")
    func chipsAndQuery() {
        let all = entries(sample)
        let result = ChatConsoleViewLogic.filtered(all, query: "write_file", kinds: [.tool, .error])
        #expect(result.map(\.text) == ["⚙︎ call write_file path=a.html", "✓ write_file → 20 B"])
    }

    @Test("A reused console never applies the previous chat's filters to restored entries")
    func filtersBelongToChat() {
        var selected = ChatConsoleFilters(sessionID: "chat-a")
        selected.query = "needle"
        selected.kinds = [.warning]

        let a = selected.scoped(to: "chat-a")
        let current = entries(["⚠︎ needle", "⚠︎ unrelated", "← reply needle"])
        #expect(ChatConsoleViewLogic.filtered(current, query: a.query, kinds: a.kinds).map(\.text)
                == ["⚠︎ needle"])

        // The first render of a new chat may precede the panel's onChange.
        let b = selected.scoped(to: "chat-b")
        #expect(b.query.isEmpty)
        #expect(b.kinds.isEmpty)
        let restored = entries(["→ restored request", "← restored reply"], previous: 2)
        let visible = ChatConsoleViewLogic.filtered(restored, query: b.query, kinds: b.kinds)
        #expect(visible.map(\.text) == restored.map(\.text))
        #expect(ChatConsoleViewLogic.rows(visible).first == .marker(.previousRun))

        selected = b
        selected.kinds = [.reply]
        #expect(selected.scoped(to: "chat-b").kinds == [.reply])
        #expect(selected.scoped(to: "chat-a").kinds.isEmpty)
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
            phase: .streaming(lastByteAt: nil), retryStatus: "⚠︎ HTTP 429")
        #expect(retry == ChatConsoleViewLogic.StatusLine(text: "⚠︎ HTTP 429", tone: .waiting))
        let phase = ChatConsoleViewLogic.statusLine(
            phase: .streaming(lastByteAt: nil), retryStatus: "")
        #expect(phase.tone == .ok)
        let approval = ChatConsoleViewLogic.statusLine(
            phase: .awaitingApproval(tool: "question"), retryStatus: nil)
        #expect(approval.tone == .waiting, "ожидание одобрения не «работа идёт»")
        let idle = ChatConsoleViewLogic.statusLine(phase: nil, retryStatus: nil)
        #expect(idle.tone == .idle)
        let review = ChatConsoleViewLogic.statusLine(phase: .finished, retryStatus: "Review retry")
        #expect(review == ChatConsoleViewLogic.StatusLine(text: "Review retry", tone: .waiting))
    }

    @Test("An inactive model pool looks like a wait only in its own chat", arguments: [Int?.none, 3])
    func retryToneFollowsItsOwnTurn(attempt: Int?) {
        let phases = TurnPhaseCenter()
        let until = Date(timeIntervalSince1970: 1_800_000_000)
        let previous = phases.begin(sessionID: "chat-a", assistantID: "same-message-id")
        let visible = phases.begin(sessionID: "chat-b", assistantID: "same-message-id")
        #expect(phases.receive(.retryWaiting(attempt: attempt, until: until), for: previous))
        #expect(phases.receive(.requestStarted, for: visible))
        #expect(phases.receive(.text("Streaming"), for: visible, now: until))

        func status(_ sessionID: String) -> ChatConsoleViewLogic.StatusLine {
            ChatConsoleViewLogic.statusLine(phase: phases.phase(for: sessionID), retryStatus: nil)
        }
        #expect(status("chat-b").tone == .ok)
        #expect(status("chat-a").tone == .waiting)
        #expect(status("chat-a").text == TurnPhase.retrying(attempt: attempt, at: until).label)

        #expect(phases.move(to: .cancelled, for: previous))
        #expect(!phases.receive(.retryWaiting(attempt: attempt, until: until), for: previous))
        #expect(status("chat-a").tone == .idle)
        #expect(status("chat-b").tone == .ok)

        let replacement = phases.begin(sessionID: "chat-a", assistantID: "same-message-id")
        #expect(phases.receive(.requestStarted, for: replacement))
        #expect(!phases.receive(.retryWaiting(attempt: attempt, until: until), for: previous))
        #expect(status("chat-a").tone == .ok)
    }
}
