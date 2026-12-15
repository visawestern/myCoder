import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Send readiness edge cases")
struct SendReadinessEdgeTests {
    @Test("whitespace-only provider IDs are rejected even when Serve is connected")
    func whitespaceProviderIsRejected() {
        #expect(SendProviderReadinessLogic.connectionValidationError(
            serverConnected: true,
            selectedProviderID: "   \n",
            customProviders: [],
            localProviderIDs: [],
            webProviderIDs: [],
            serverProviderIDs: [],
            webConnected: nil
        ) != nil)
    }
}
