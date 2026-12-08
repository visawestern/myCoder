import Foundation
import Testing
@testable import myCoder

/// Guard-ветви AppState-extension методов, не требующие сети/БД/NSApp.
@MainActor
@Suite("AppState extension — guard-ветви")
struct AppStateGuardPathsTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "guardpaths-\(UUID().uuidString)")!)
    }

    @Test("sessionTranscriptMarkdown: неизвестный id → nil")
    func transcriptUnknown() {
        let state = makeState()
        #expect(state.sessionTranscriptMarkdown(sessionId: "no-such") == nil)
    }

    @Test("exportSessionTranscript: неизвестный id → nil (без save panel)")
    func exportTranscriptUnknown() async {
        let state = makeState()
        #expect(await state.exportSessionTranscript(sessionId: "no-such") == nil)
    }

    @Test("exportProjectHistory: без workspace → nil")
    func exportHistoryNoWorkspace() {
        let state = makeState()
        #expect(state.exportProjectHistory() == nil)
        #expect(state.importProjectHistory(Data()) == nil)
    }

    @Test("selectedWebProviderConfig / efforts: без web-провайдера → nil/пусто")
    func webProviderEmpty() {
        let state = makeState()
        #expect(state.selectedWebProviderConfig == nil)
        #expect(state.availableWebEffortsForSelectedProvider.isEmpty)
        #expect(state.selectedWebEffort == nil)
    }

    @Test("goalContext: nil id → контекст без чата")
    func goalContextNil() {
        let state = makeState()
        let ctx = state.goalContext(for: nil)
        #expect(ctx.chatID == nil)
    }

    @Test("currentSessionGoal: без сессии → nil")
    func currentGoalNil() {
        let state = makeState()
        #expect(state.currentSessionGoal == nil)
    }
}
