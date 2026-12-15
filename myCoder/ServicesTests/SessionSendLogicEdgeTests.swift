import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `SessionSendLogic` и `ConversationCompactionLogic`:
/// sendMode/agentMode, длительность, статус-текст, restoreSelections,
/// reconciliation и ошибки суммаризатора. Чистая логика, без сети/UI.
@Suite("Session send / compaction — граничные ветви")
struct SessionSendLogicEdgeTests {

    private func response(_ json: String) throws -> MimoMessageResponse {
        try JSONDecoder().decode(MimoMessageResponse.self, from: Data(json.utf8))
    }

    // MARK: - SessionSendLogic

    @Test("sendMode: все три режима агента")
    func sendModeAllCases() {
        #expect(SessionSendLogic.sendMode(for: .build) == "build")
        #expect(SessionSendLogic.sendMode(for: .plan) == "plan")
        #expect(SessionSendLogic.sendMode(for: .compose) == "compose")
    }

    @Test("agentMode: регистр, все значения и неизвестное → nil")
    func agentModeBranches() {
        #expect(SessionSendLogic.agentMode(from: "BUILD") == .build)
        #expect(SessionSendLogic.agentMode(from: "plan") == .plan)
        #expect(SessionSendLogic.agentMode(from: "compose") == .compose)
        #expect(SessionSendLogic.agentMode(from: "unknown") == nil)
        #expect(SessionSendLogic.agentMode(from: nil) == nil)
    }

    @Test("workedDurationLabel: секунды / минуты / часы")
    func workedDurationBranches() {
        let base = Date(timeIntervalSince1970: 0)
        #expect(SessionSendLogic.workedDurationLabel(since: base, until: base.addingTimeInterval(5)) == "Worked for 5s")
        #expect(SessionSendLogic.workedDurationLabel(since: base, until: base.addingTimeInterval(125)) == "Worked for 2m 5s")
        #expect(SessionSendLogic.workedDurationLabel(since: base, until: base.addingTimeInterval(3660)) == "Worked for 1h 1m")
    }

    @Test("SendStatusText: все комбинации provider/model")
    func sendStatusTextBranches() {
        #expect(SendStatusText.waitingForResponse(modelID: "m", providerName: "P") == "Waiting for P (m) to respond…")
        #expect(SendStatusText.waitingForResponse(modelID: "", providerName: "P") == "Waiting for P to respond…")
        #expect(SendStatusText.waitingForResponse(modelID: "m", providerName: "  ") == "Waiting for m to respond…")
        #expect(SendStatusText.waitingForResponse(modelID: "", providerName: nil) == "Waiting for the provider to respond…")
        #expect(SendStatusText.thinkingPlaceholder(modelID: "m") == "Thinking… (m)")
    }

    @Test("restoreSelections: model/provider из info и вложенной model")
    func restoreSelectionsFallbacks() throws {
        let withModel = try response("""
        {"info":{"role":"user","agent":"build","model":{"modelID":"inner","providerID":"pinner","variant":"vinner"}}}
        """)
        let sel = SessionSendLogic.restoreSelections(from: [withModel])
        #expect(sel?.agentMode == .build)
        #expect(sel?.modelID == "inner")
        #expect(sel?.providerID == "pinner")
        #expect(sel?.variant == "vinner")

        let direct = try response("""
        {"info":{"role":"user","modelID":"direct","providerID":"pdirect","variant":"vdirect"}}
        """)
        let sel2 = SessionSendLogic.restoreSelections(from: [direct])
        #expect(sel2?.modelID == "direct")
        #expect(sel2?.providerID == "pdirect")
        #expect(sel2?.variant == "vdirect")
    }

    @Test("restoreSelections: нет user-сообщения → nil")
    func restoreSelectionsNoUser() throws {
        let assistant = try response(#"{"info":{"role":"assistant"}}"#)
        #expect(SessionSendLogic.restoreSelections(from: [assistant]) == nil)
    }

    @Test("assistant ID reconciliation и ожидание SSE")
    func assistantIDAndSSE() throws {
        #expect(SessionSendLogic.reconcileAssistantMessageID(localID: "local", serverID: "srv") == "srv")
        #expect(SessionSendLogic.reconcileAssistantMessageID(localID: nil, serverID: "srv") == "srv")
        #expect(SessionSendLogic.assistantUpdateID(localID: "local", serverID: "srv") == "local")
        #expect(SessionSendLogic.assistantUpdateID(localID: nil, serverID: "srv") == "srv")

        let assistant = try response(#"{"info":{"role":"assistant"}}"#)
        #expect(SessionSendLogic.assistantResponse(from: [assistant])?.info?.role == "assistant")
        #expect(SessionSendLogic.shouldAwaitSSE(responseMessages: [], hasPendingQuestion: false))
        #expect(!SessionSendLogic.shouldAwaitSSE(responseMessages: [assistant], hasPendingQuestion: false))
        #expect(!SessionSendLogic.shouldAwaitSSE(responseMessages: [], hasPendingQuestion: true))
    }

    @Test("shouldCreateNewSession / resolvedSessionID")
    func sessionIDHelpers() {
        #expect(SessionSendLogic.shouldCreateNewSession(selectedSessionID: nil))
        #expect(SessionSendLogic.shouldCreateNewSession(selectedSessionID: ""))
        #expect(!SessionSendLogic.shouldCreateNewSession(selectedSessionID: "s1"))
        #expect(SessionSendLogic.resolvedSessionID(selectedSessionID: "s1", newlyCreatedID: "new") == "s1")
        #expect(SessionSendLogic.resolvedSessionID(selectedSessionID: nil, newlyCreatedID: "new") == "new")
    }

    // MARK: - ConversationCompactionLogic

    private func message(_ role: MessageRole, _ content: String) -> Message {
        Message(role: role, content: content, isFinished: true)
    }

    @Test("plan: только system-сообщения не дают плана")
    func planSystemOnly() {
        let msgs = [message(.system, "instruction 1"), message(.system, "instruction 2")]
        #expect(ConversationCompactionLogic.plan(messages: msgs) == nil)
    }

    @Test("transcript: system-роль и пустое тело помечаются")
    func transcriptSystemAndEmptyBody() {
        let msgs = [message(.system, ""), message(.user, "hi")]
        let text = ConversationCompactionLogic.transcript(messages: msgs)
        #expect(text.contains("system: (empty)"))
        #expect(text.contains("user: hi"))
    }

    @Test("ConversationSummarizerError: оба описания")
    func summarizerErrorDescriptions() {
        #expect(ConversationSummarizerError.nothingToCompact.errorDescription?.contains("short") == true)
        #expect(ConversationSummarizerError.emptySummary.errorDescription?.contains("empty") == true)
    }

    @Test("Суммаризатор: ошибка транспорта пробрасывается")
    func summarizerPropagatesTransportError() async {
        enum TestError: Error { case boom }
        let summarizer = ConversationSummarizer(transport: { _ in throw TestError.boom })
        let msgs = [message(.user, "a"), message(.assistant, "b")]
        do {
            _ = try await summarizer.summarize(messages: msgs)
            Issue.record("ожидалась ошибка транспорта")
        } catch is TestError {
            // честно проброшено
        } catch {
            Issue.record("неверный тип ошибки: \(error)")
        }
    }
}
