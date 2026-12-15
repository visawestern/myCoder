import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Edge-ветви AgentResourceInstaller без сети/файлов: описания ошибок и
/// токен-фетчер через MCPTokenFetching.
@Suite("AgentResourceInstaller — ошибки и токены")
struct AgentResourceInstallerEdgeTests {

    @Test("AgentResourceInstallError: описания всех кейсов")
    func errorDescriptions() {
        #expect(AgentResourceInstallError.catalogMissing.errorDescription?.contains("catalog") == true)
        #expect(AgentResourceInstallError.skillSourceMissing("sk1").errorDescription?.contains("sk1") == true)
        #expect(AgentResourceInstallError.tokenFetchFailed("boom").errorDescription?.contains("boom") == true)
        #expect(AgentResourceInstallError.writeFailed("denied").errorDescription?.contains("denied") == true)
    }

    @Test("fetchToken: невалидный URL spec → tokenFetchFailed")
    func fetchTokenInvalidURL() async throws {
        let fetcher = LiveMCPTokenFetcher()
        let spec = CatalogMCPTokenSpec(url: "not a url", method: "POST", body: "", tokenKeys: ["token"])
        do {
            _ = try await fetcher.fetchToken(using: spec)
            Issue.record("expected tokenFetchFailed")
        } catch let error as AgentResourceInstallError {
            if case .tokenFetchFailed = error { /* ожидаемо */ }
            else { Issue.record("wrong error: \(error)") }
        }
    }
}
