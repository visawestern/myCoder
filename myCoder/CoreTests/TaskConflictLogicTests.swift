import Foundation
import Testing
@testable import MyCoderCore

@Suite("Task conflict analysis")
struct TaskConflictLogicTests {

    @Test("explicit file paths are extracted from text")
    func explicitPaths() {
        let text = "Поправь myCoder/Sources/UILayer/App/AppState.swift и README.md, проверь ./scripts/run-tests-only.sh"
        let paths = TaskConflictLogic.explicitPaths(in: text)
        #expect(paths.contains("myCoder/Sources/UILayer/App/AppState.swift"))
        #expect(paths.contains("README.md"))
        #expect(paths.contains("./scripts/run-tests-only.sh"))
    }

    @Test("URLs, IPs and versions are not paths")
    func rejectsNoise() {
        let text = "смотри https://example.com/a/b.html и 127.0.0.1 и v1.2"
        #expect(TaskConflictLogic.explicitPaths(in: text).isEmpty)
    }

    @Test("relative paths normalise against the project root")
    func normalize() {
        let normalized = TaskConflictLogic.normalize(
            ["Sources/A.swift", "./Sources/../Sources/B.swift", "/tmp/x/C.swift"],
            projectRoot: "/proj")
        #expect(normalized == ["/proj/Sources/A.swift", "/proj/Sources/B.swift", "/tmp/x/C.swift"])
    }

    @Test("the same file written differently still overlaps")
    func overlapAfterNormalization() {
        let targets = TaskConflictLogic.normalize(["./a/b.swift"], projectRoot: "/p")
        let touched = TaskConflictLogic.normalize(["a/b.swift"], projectRoot: "/p")
        #expect(TaskConflictLogic.overlap(targets: targets, touched: touched) == ["/p/a/b.swift"])
    }

    @Test("mutation intent is recognised in both languages")
    func mutationIntent() {
        #expect(TaskConflictLogic.isMutationIntent("исправь баг в парсере"))
        #expect(TaskConflictLogic.isMutationIntent("fix the parser bug"))
        #expect(!TaskConflictLogic.isMutationIntent("что делает этот файл?"))
    }

    @Test("a mutation may run in parallel only with worktree isolation")
    func mutationNeedsWorktree() {
        #expect(!TaskConflictLogic.mayRunInParallel(
            targets: ["/p/a.swift"], touched: [], mutationIntent: true, worktreeMode: false))
        #expect(TaskConflictLogic.mayRunInParallel(
            targets: ["/p/a.swift"], touched: [], mutationIntent: true, worktreeMode: true))
    }

    @Test("a mutation with unknown targets is never parallel")
    func unknownTargetsConflict() {
        #expect(!TaskConflictLogic.mayRunInParallel(
            targets: [], touched: [], mutationIntent: true, worktreeMode: true))
    }

    @Test("read-only work runs in parallel unless it touches running files")
    func readOnlyRules() {
        #expect(TaskConflictLogic.mayRunInParallel(
            targets: ["/p/a.swift"], touched: ["/p/b.swift"], mutationIntent: false, worktreeMode: false))
        #expect(!TaskConflictLogic.mayRunInParallel(
            targets: ["/p/a.swift"], touched: ["/p/a.swift"], mutationIntent: false, worktreeMode: false))
    }
}
