import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Аудит 2026-12-11, F05: `git_push` выполняется без подтверждения, а
/// модельные `remote`/`branch` только экранировались для shell. Refspec
/// `+main` делал force-push, `:main` удалял ветку, `--mirror` становился
/// опцией push.
@MainActor
@Suite("Git tools — инъекция опций и refspec")
struct GitRefArgumentInjectionTests {

    @Test("Опасные значения branch отклоняются")
    func rejectsUnsafeBranches() {
        for value in ["+main", ":main", "-f", "--force", "main:other", "a b", "a..b", "x@{1}", "x\u{07}"] {
            #expect(ProjectWebToolExecutor.unsafeGitRefArgument(value, isRemote: false) != nil, "\(value)")
        }
    }

    @Test("Опасные значения remote отклоняются")
    func rejectsUnsafeRemotes() {
        for value in ["--mirror", "--force", "-o", "+origin"] {
            #expect(ProjectWebToolExecutor.unsafeGitRefArgument(value, isRemote: true) != nil, "\(value)")
        }
    }

    @Test("Обычные значения проходят")
    func acceptsOrdinaryValues() {
        #expect(ProjectWebToolExecutor.unsafeGitRefArgument("main", isRemote: false) == nil)
        #expect(ProjectWebToolExecutor.unsafeGitRefArgument("feature/login-v2", isRemote: false) == nil)
        #expect(ProjectWebToolExecutor.unsafeGitRefArgument("", isRemote: false) == nil)
        #expect(ProjectWebToolExecutor.unsafeGitRefArgument("origin", isRemote: true) == nil)
        #expect(ProjectWebToolExecutor.unsafeGitRefArgument("git@github.com:me/repo.git", isRemote: true) == nil)
    }
}
