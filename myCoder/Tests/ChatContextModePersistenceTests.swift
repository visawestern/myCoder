import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Режим контекста запоминается на каждый чат: свой режим у каждого чата
/// применяется при его выборе и пишется обратно при изменении.
@MainActor
@Suite("Chat context mode — per-session persistence")
struct ChatContextModePersistenceTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "ctxmode-\(UUID().uuidString)")!)
    }

    @Test("каждый чат помнит свой режим контекста")
    func modeIsRememberedPerChat() {
        let state = makeState()
        var a = state.createStandaloneSession(title: "Chat A")
        a.contextModeRaw = ContextMode.pointContext.rawValue
        var b = state.createStandaloneSession(title: "Chat B")
        b.contextModeRaw = ContextMode.orchestrator.rawValue
        if let i = state.sessions.firstIndex(where: { $0.id == a.id }) { state.sessions[i] = a }
        if let i = state.sessions.firstIndex(where: { $0.id == b.id }) { state.sessions[i] = b }

        state.selectedSession = a
        #expect(state.contextMode == .pointContext)
        state.selectedSession = b
        #expect(state.contextMode == .orchestrator)

        // Изменение в чате B пишется в B и не трогает A. Повторный выбор —
        // из массива sessions (как сайдбар), а не из локальной копии теста.
        state.contextMode = .normal
        state.selectedSession = state.sessions.first { $0.id == a.id }
        #expect(state.contextMode == .pointContext)
        state.selectedSession = state.sessions.first { $0.id == b.id }
        #expect(state.contextMode == .normal)
    }

    @Test("режим в БД: roundtrip и очистка")
    func dbRoundTrip() throws {
        let manager = DatabaseManager.createInMemory()
        // Строка сессии создаётся при создании сессии (draft — update-only, F-R5-10).
        try manager.insertSession(id: "s1", projectId: "/tmp/p", title: "T", directory: "/tmp/p")
        try manager.setSessionDraft(sessionId: "s1", text: "x", attachmentsJSON: nil)
        try manager.setSessionContextMode(sessionId: "s1", modeRaw: "orchestrator")
        #expect(try manager.getSessionContextMode(sessionId: "s1") == "orchestrator")
        try manager.setSessionContextMode(sessionId: "s1", modeRaw: nil)
        #expect(try manager.getSessionContextMode(sessionId: "s1") == nil)
        #expect(try manager.getSessionContextMode(sessionId: "missing") == nil)
    }

    @Test("кастомный routing-селектор стоит перед провайдером в панели ввода")
    func routingSelectorBeforeProvider() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/InputControls.swift")
        guard let routing = source.range(of: "ModelRoutingMenu()"),
              let provider = source.range(of: "ProviderSelectorMenu()") else {
            Issue.record("селекторы не найдены в InputControls")
            return
        }
        #expect(routing.lowerBound < provider.lowerBound,
                "ModelRoutingMenu должен идти перед ProviderSelectorMenu")
    }
}
