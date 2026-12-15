import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("WEB-07 captcha resolution policy")
struct WebCaptchaResolutionLogicTests {
    @Test("captcha state keeps the agent waiting")
    func captchaKeepsWaiting() {
        #expect(WebCaptchaResolutionLogic.action(for: WebSessionState.captchaRequired) == .wait)
    }

    @Test("connected state resumes the same browser turn")
    func connectedResumes() {
        #expect(WebCaptchaResolutionLogic.action(for: WebSessionState.connected) == .resume)
    }

    @Test("logout aborts captcha wait")
    func logoutAborts() {
        #expect(WebCaptchaResolutionLogic.action(for: WebSessionState.loggedOut) == .abort)
    }

    @Test("limit reached aborts honestly instead of polling forever")
    func limitReachedAborts() {
        #expect(WebCaptchaResolutionLogic.action(for: WebSessionState.limitReached) == .abort)
    }

    @Test("unknown state keeps waiting")
    func unknownWaits() {
        #expect(WebCaptchaResolutionLogic.action(for: WebSessionState.unknown) == .wait)
    }
}
