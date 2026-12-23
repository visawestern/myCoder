import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

/// Ordinary tests of the same projection used by the storage controls.
/// No mounted view, application state, preferences or files are needed.
@Suite("Storage maintenance presentation")
struct StorageMaintenancePresentationModelTests {
    private enum FixtureFailure: Error { case blocked }

    private func makePresentation(summary: BulkChatDeletionSummary? = nil,
                                  observation: StorageResetObservation = .init())
        -> StorageMaintenancePresentation {
        StorageMaintenancePresentation(
            stats: StorageStats(databaseSize: 64_000, snapshotSize: 12_000, messageCount: 9,
                                sessionCountsByProject: [
                                    (projectId: "Fixture A", active: 1, archived: 1),
                                    (projectId: "Fixture B", active: 2, archived: 0)
                                ]),
            bulkDeletionSummary: summary, resetObservation: observation, language: .russian
        )
    }

    @Test("Sizes use the supplied physical aggregate, not a sum repeated for each project")
    func usage() {
        let presentation = makePresentation()
        let stats = presentation.stats
        #expect(presentation.sizeStats.map(\.value) == [
            stats.databaseSizeFormatted, stats.snapshotSizeFormatted, stats.totalSizeFormatted
        ])
        #expect(presentation.sizeStats.map(\.title) == [
            presentation.text(.locDatabase), presentation.text(.locSnapshots), presentation.text(.locTotal)
        ])
        #expect(presentation.sizeStats.map(\.icon) == [
            "externaldrive", "clock.arrow.circlepath", "externaldrive.fill"
        ])
        #expect(presentation.countStats.map(\.value) == ["9", "3", "1"])
        #expect(presentation.bulkStatusText == nil)
        #expect(presentation.resetWarning == nil)
    }

    @Test("A mixed outcome is reported truthfully; zero deletion is distinct from no observation")
    func deletionSummary() {
        var summary = BulkChatDeletionSummary()
        let noMatches = makePresentation(summary: summary)
        #expect(noMatches.bulkStatusText == "Удалено чатов: 0.")
        #expect(!noMatches.bulkStatusIsFailure)

        summary.attempt { 2 }
        summary.attempt { throw FixtureFailure.blocked }
        summary.attempt { 2 }
        let mixed = makePresentation(summary: summary)
        #expect(mixed.bulkStatusText == "Удалено чатов: 4.\nРазделов с ошибкой: 1. В них чаты не удалены.")
        #expect(mixed.bulkStatusIsFailure)
    }

    @Test("Cache outcome displays only a recorded failure and clears that warning on successful retry")
    func cacheWarning() {
        let initial = StorageResetObservation()
        let failed = initial.recordingCacheClearFailure(true)
        #expect(makePresentation(observation: initial).resetWarning == nil)
        #expect(makePresentation(observation: failed).resetWarning
                == "Не всё удалось очистить. Некоторые данные могли сохраниться.")
        let retried = failed.recordingCacheClearFailure(false)
        #expect(makePresentation(observation: retried).resetWarning == nil)
    }
}
