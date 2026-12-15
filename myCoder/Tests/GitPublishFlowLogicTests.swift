import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Покрытие GitPublishFlowLogic (чистая логика публикации) и
/// OutputAccumulator (накопитель вывода subprocess с one-time code).
@MainActor
@Suite("GitPublishFlowLogic + OutputAccumulator")
struct GitPublishFlowLogicTests {

    // MARK: - brewExecutablePath / ghExecutablePath

    @Test("brewExecutablePath: первый существующий путь")
    func brewPath() {
        let existing = ["/a/brew"]
        #expect(GitPublishFlowLogic.brewExecutablePath(
            searchPaths: ["/x", "/a/brew", "/y"],
            fileExists: { existing.contains($0) }) == "/a/brew")
        #expect(GitPublishFlowLogic.brewExecutablePath(
            searchPaths: ["/x"], fileExists: { _ in false }) == nil)
    }

    @Test("ghExecutablePath: первый существующий путь")
    func ghPath() {
        #expect(GitPublishFlowLogic.ghExecutablePath(
            searchPaths: ["/a/gh", "/b"],
            fileExists: { $0 == "/a/gh" }) == "/a/gh")
        #expect(GitPublishFlowLogic.ghExecutablePath(
            searchPaths: ["/a", "/b"], fileExists: { _ in false }) == nil)
    }

    // MARK: - status / step

    @Test("status: не установлен / не авторизован / готов")
    func statusCases() {
        #expect(GitPublishFlowLogic.status(ghInstalled: false, authStatusExitCode: nil) == .notInstalled)
        #expect(GitPublishFlowLogic.status(ghInstalled: true, authStatusExitCode: 1) == .notAuthenticated)
        #expect(GitPublishFlowLogic.status(ghInstalled: true, authStatusExitCode: 0) == .ready)
    }

    @Test("step: маппинг статуса на шаг")
    func stepCases() {
        #expect(GitPublishFlowLogic.step(for: .notInstalled) == .installCLI)
        #expect(GitPublishFlowLogic.step(for: .notAuthenticated) == .signIn)
        #expect(GitPublishFlowLogic.step(for: .ready) == .publishForm)
    }

    // MARK: - suggestedRepoName

    @Test("suggestedRepoName: нормализация и схлопывание")
    func suggestedRepoNameCases() {
        #expect(GitPublishFlowLogic.suggestedRepoName(from: "My Project") == "My-Project")
        #expect(GitPublishFlowLogic.suggestedRepoName(from: "a--b") == "a-b")
        #expect(GitPublishFlowLogic.suggestedRepoName(from: "  ") == "new-project")
        #expect(GitPublishFlowLogic.suggestedRepoName(from: "---") == "new-project")
        #expect(GitPublishFlowLogic.suggestedRepoName(from: "Keep_It-1.2") == "Keep_It-1.2")
        #expect(GitPublishFlowLogic.suggestedRepoName(from: "Привет") == "Привет")
    }

    @Test("isValidRepoName: непустое имя")
    func isValidRepoNameCases() {
        #expect(GitPublishFlowLogic.isValidRepoName("repo"))
        #expect(GitPublishFlowLogic.isValidRepoName("") == false)
        #expect(GitPublishFlowLogic.isValidRepoName("   ") == false)
    }

    // MARK: - oneTimeCode

    @Test("oneTimeCode: извлекает код вида ABCD-EFGH")
    func oneTimeCodeCases() {
        let out = """
        First copy your one-time code:
        1B2C-D3E4
        Then press Enter to open github.com in your browser…
        """
        #expect(GitPublishFlowLogic.oneTimeCode(from: out) == "1B2C-D3E4")
        #expect(GitPublishFlowLogic.oneTimeCode(from: "no code here") == nil)
        #expect(GitPublishFlowLogic.oneTimeCode(from: "short-CODE") == nil)
        #expect(GitPublishFlowLogic.oneTimeCode(from: "") == nil)
    }

    // MARK: - createRepoArguments

    @Test("createRepoArguments: public/private")
    func createRepoArgs() {
        #expect(GitPublishFlowLogic.createRepoArguments(repoName: "r", isPublic: true) == [
            "repo", "create", "r", "--public", "--source=.", "--remote=origin", "--push"])
        #expect(GitPublishFlowLogic.createRepoArguments(repoName: "r", isPublic: false) == [
            "repo", "create", "r", "--private", "--source=.", "--remote=origin", "--push"])
    }

    // MARK: - OutputAccumulator

    @Test("OutputAccumulator: накопление, one-time code ровно один раз")
    func accumulator() {
        let acc = OutputAccumulator()
        #expect(acc.append("First part ") == nil)
        #expect(acc.append("1B2C-D3E4 more") == "1B2C-D3E4")
        // Повторный код не сообщается повторно.
        #expect(acc.append("1B2C-D3E4 again") == nil)
        #expect(acc.text.contains("First part 1B2C-D3E4 more1B2C-D3E4 again"))
    }

    @Test("OutputAccumulator: код через несколько чанков")
    func accumulatorSplit() {
        let acc = OutputAccumulator()
        #expect(acc.append("1B2C-") == nil)
        #expect(acc.append("D3E4") == "1B2C-D3E4")
        #expect(acc.text == "1B2C-D3E4")
    }

    // MARK: - GitHubCLIError

    @Test("GitHubCLIError: описания")
    func errorDescriptions() {
        #expect(GitHubCLIError.brewNotFound.errorDescription?.contains("Homebrew") == true)
        #expect(GitHubCLIError.commandFailed("boom").errorDescription == "boom")
    }
}
