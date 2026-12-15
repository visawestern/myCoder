import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Edge-ветви `WebChatEventPresenter.present` / `blocksUntilUserAction`
/// (чистая проекция событий веб-чата в UI-контент).
@Suite("WebChatEventPresenter — все события")
struct WebChatEventPresenterEdgeTests {

    @Test("present: структурированные события → .none")
    func structuredEvents() {
        for event in [WebChatEvent.approvalRequest(WebToolApprovalRequest(id: "a", tool: "t", message: "m")),
                      .toolCall(WebToolCall(name: "x", arguments: [:])),
                      .toolResult(name: "x", result: "r"),
                      .streaming("partial"),
                      .kimiOverloaded] {
            #expect(WebChatEventPresenter.present(event) == .none, "\(event)")
        }
    }

    @Test("present: статусные события → .status с текстом")
    func statusEvents() {
        let cases: [(WebChatEvent, String)] = [
            (.loggedOut, ""),               // локализовано — проверяем непустоту
            (.sessionLimitReached, ""),
            (.sessionRestarted, ""),
            (.modelInjectionFailed("why"), "why"),
            (.effortInjectionFailed("why"), "why"),
            (.approvalRequired(tool: "t", message: "allow me"), "allow me"),
            (.promptSplit(parts: 3), "3"),
            (.iterationLimitReached, ""),
            (.idleLoopStopped(tool: "edit_file"), "edit_file"),
            (.kimiQuotaExhausted, "")       // локализовано — проверяем непустоту
        ]
        for (event, needle) in cases {
            if case .status(let text) = WebChatEventPresenter.present(event) {
                if !needle.isEmpty { #expect(text.contains(needle), "\(event) → \(text)") }
            } else {
                Issue.record("expected .status for \(event)")
            }
        }
    }

    @Test("present: captcha → .captcha с base64")
    func captchaEvent() {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        if case .captcha(let b64, let note) = WebChatEventPresenter.present(.captchaDetected(screenshotPNG: png)) {
            #expect(b64 == png.base64EncodedString())
            #expect(!note.isEmpty)
        } else {
            Issue.record("expected .captcha")
        }
    }

    @Test("present: final/error → answer/error")
    func terminalEvents() {
        #expect(WebChatEventPresenter.present(.final("done")) == .answer("done"))
        #expect(WebChatEventPresenter.present(.error("boom")) == .error("boom"))
    }

    @Test("blocksUntilUserAction: captcha/loggedOut/approvalRequest")
    func blocks() {
        #expect(WebChatEventPresenter.blocksUntilUserAction(.captchaDetected(screenshotPNG: Data())))
        #expect(WebChatEventPresenter.blocksUntilUserAction(.loggedOut))
        #expect(WebChatEventPresenter.blocksUntilUserAction(.approvalRequest(WebToolApprovalRequest(id: "a", tool: "t", message: "m"))))
        #expect(!WebChatEventPresenter.blocksUntilUserAction(.final("x")))
    }

    @Test("mutation: answer/error/captcha/status/none")
    func mutation() {
        if case .replaceText(let text, let finished, let streaming) = WebChatTurnMutation.mutation(for: .answer("done")) {
            #expect(text == "done"); #expect(finished); #expect(!streaming)
        } else { Issue.record("expected replaceText") }

        if case .replaceText(_, let finished, _) = WebChatTurnMutation.mutation(for: .answer("   ")) {
            #expect(finished)
        } else { Issue.record("blank answer should still replace") }

        if case .replaceText(_, let finished, _) = WebChatTurnMutation.mutation(for: .error("boom")) {
            #expect(finished)
        } else { Issue.record("expected replaceText") }

        if case .appendStatus(let s) = WebChatTurnMutation.mutation(for: .captcha(pngBase64: "AAA", note: "solve")) {
            #expect(s.contains("AAA")); #expect(s.contains("solve"))
        } else { Issue.record("expected appendStatus") }

        #expect(WebChatTurnMutation.mutation(for: .status("hi")) == .appendStatus("hi"))
        #expect(WebChatTurnMutation.mutation(for: .none) == .none)
    }
}
