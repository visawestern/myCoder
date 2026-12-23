import Testing
import MyCoderCore

@Suite("Bulk chat deletion display")
struct BulkChatDeletionSummaryTests {
    private enum FixtureError: Error { case failed }

    @Test("Committed sections remain counted despite a failed section between them")
    func mixedResult() {
        var summary = BulkChatDeletionSummary()
        summary.attempt { 2 }
        summary.attempt { throw FixtureError.failed }
        summary.attempt { 1 }

        #expect(summary.committedChats == 3)
        #expect(summary.failedScopes == 1)
        #expect(summary.statusText(language: .russian)
                == "Удалено чатов: 3.\nРазделов с ошибкой: 1. В них чаты не удалены.")
    }

    @Test("No matching chats is different from a section failing to run")
    func zeroDoesNotHideFailure() {
        var none = BulkChatDeletionSummary()
        none.attempt { 0 }
        #expect(none.statusText(language: .english) == "Chats deleted: 0.")

        var failure = BulkChatDeletionSummary()
        failure.attempt { throw FixtureError.failed }
        #expect(failure.statusText(language: .english)
                == "Chats deleted: 0.\nSections with errors: 1. No chats were deleted in those sections.")
    }
}
