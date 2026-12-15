import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("WEB-26 retry context coherence")
struct WebRetryContextLogicTests {
    @Test("catalog refresh retry preserves existing remote chat context")
    func retryPreservesFirstMessageFlag() {
        #expect(!WebRetryContextLogic.isFirstMessageForRetry(originalIsFirst: false))
        #expect(WebRetryContextLogic.isFirstMessageForRetry(originalIsFirst: true))
    }
}
