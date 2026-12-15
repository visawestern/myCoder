import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Чистые edge-ветви аккумулятора вывода GitHub CLI и ошибок/аргументов
/// publish-flow (без вызова самого `gh`).
@Suite("GitHub CLI — аккумулятор и publish-логика")
struct GitHubCLIAccumulatorTests {

    @Test("OutputAccumulator: код возвращается один раз, куски склеиваются")
    func accumulatorReportsCodeOnce() {
        let acc = OutputAccumulator()
        #expect(acc.append("One-time code: ABCD") == nil)  // неполный код
        #expect(acc.append("-EFGH\n") == "ABCD-EFGH")       // код собран
        #expect(acc.append("ABCD-EFGH again") == nil)       // второй раз не сообщаем
        #expect(acc.text == "One-time code: ABCD-EFGH\nABCD-EFGH again")
    }

    @Test("OutputAccumulator: без кода всегда nil")
    func accumulatorNoCode() {
        let acc = OutputAccumulator()
        #expect(acc.append("nothing here") == nil)
        #expect(acc.append(" still nothing") == nil)
        #expect(acc.text == "nothing here still nothing")
    }

    @Test("GitHubCLIError: описания")
    func errorDescriptions() {
        #expect(GitHubCLIError.brewNotFound.errorDescription?.contains("Homebrew") == true)
        #expect(GitHubCLIError.commandFailed("boom").errorDescription == "boom")
    }

    @Test("GitPublishFlowLogic: oneTimeCode и аргументы repo create")
    func publishLogic() {
        #expect(GitPublishFlowLogic.oneTimeCode(from: "code A1B2-C3D4.") == "A1B2-C3D4")
        #expect(GitPublishFlowLogic.oneTimeCode(from: "lowercase a1b2-c3d4") == nil)
        let args = GitPublishFlowLogic.createRepoArguments(repoName: "repo", isPublic: true)
        #expect(args.contains("repo") && args.contains("create"))
        #expect(args.contains("--public"))
        #expect(!args.contains("--private"))
    }
}
