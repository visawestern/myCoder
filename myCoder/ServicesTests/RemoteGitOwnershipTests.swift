import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Исполняем тот же барьер после получения диффа, что и AppState;
/// сервер, Git и файловое дерево не участвуют.
@MainActor
@Suite("Ответ Git обновляет только выбранный чат")
struct RemoteGitOwnershipTests {
    private enum FixtureError: Error, Equatable { case unavailable }

    private let files = [
        MimoVcsFileDiff(path: "old.swift", status: "modified", additions: 3, deletions: 2)
    ]
    private let summary = MimoSessionSummary(additions: 9, deletions: 4, files: 1)

    @Test("На открытом чате применяются файлы и их итог")
    func currentResponseUsesDiffTotals() async {
        let result = await simulate(.success(files), selectionAfterFetch: "original")
        #expect(result.files == files)
        #expect(result.totals == "+3 -2")
        #expect(result.changes == 1)
        #expect(result.errors == [])
    }

    @Test("Пустой ответ обновляет список, а итог берёт из сводки")
    func currentEmptyResponseUsesSummaryTotals() async {
        let result = await simulate(.success([]), selectionAfterFetch: "original")
        #expect(result.files == [])
        #expect(result.totals == "+9 -4")
        #expect(result.changes == 1)
        #expect(result.errors == [])
    }

    @Test("При ошибке пишется только сводка, без подмены списка файлов")
    func currentFailureUsesSummaryOnly() async {
        let result = await simulate(.failure(.unavailable), selectionAfterFetch: "original")
        #expect(result.files == nil)
        #expect(result.totals == "+9 -4")
        #expect(result.changes == 1)
        #expect(result.errors == [.unavailable])
    }

    @Test("Без сводки ошибка не публикует выдуманный итог")
    func currentFailureWithoutSummaryChangesNothing() async {
        let result = await simulate(.failure(.unavailable), selectionAfterFetch: "original", hasSummary: false)
        #expect(result.files == nil)
        #expect(result.totals == nil)
        #expect(result.changes == 0)
        #expect(result.errors == [.unavailable])
    }

    @Test("Дифф старого чата не применяется, если выбор изменился за время чтения",
          arguments: ["other", nil] as [String?])
    func staleSuccessDoesNotOverwrite(selection: String?) async {
        let result = await simulate(.success(files), selectionAfterFetch: selection)
        #expect(result.files == nil)
        #expect(result.totals == nil)
        #expect(result.changes == 0)
        #expect(result.errors == [])
    }

    @Test("Ошибка старого чата диагностируется, но не подставляет его сводку",
          arguments: ["other", nil] as [String?])
    func staleFailureDoesNotOverwrite(selection: String?) async {
        let result = await simulate(.failure(.unavailable), selectionAfterFetch: selection)
        #expect(result.files == nil)
        #expect(result.totals == nil)
        #expect(result.changes == 0)
        #expect(result.errors == [.unavailable])
    }

    private struct Publications {
        var files: [MimoVcsFileDiff]?
        var totals: String?
        var changes = 0
        var errors: [FixtureError] = []
    }

    private func simulate(_ reply: Result<[MimoVcsFileDiff], FixtureError>, selectionAfterFetch: String?,
                          hasSummary: Bool = true) async -> Publications {
        var selected: String? = "original"
        var published = Publications()
        await SessionContextLoader.refreshRemoteGit(
            sessionID: "original",
            summary: hasSummary ? summary : nil,
            selectedSessionID: { selected },
            fetchDiff: {
                await Task.yield()
                selected = selectionAfterFetch
                return try reply.get()
            },
            apply: { update in
                published.changes += 1
                switch update {
                case .diff(let files, let totals):
                    published.files = files
                    published.totals = totals.formatted
                case .summary(let totals):
                    published.totals = totals.formatted
                }
            },
            reportFailure: { error in
                guard let failure = error as? FixtureError else {
                    Issue.record("Неожиданная диагностика: \(error)")
                    return
                }
                published.errors.append(failure)
            }
        )
        return published
    }
}
