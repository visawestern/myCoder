import Foundation
import Testing
@testable import MyCoderServices

@MainActor
struct AppEnvironmentGoalCompletionAttemptTests {
    @Test("Одинаковый UUID цели не делит предел доработок между окружениями")
    func sameGoalIDKeepsSeparateRetryBudgets() {
        let a = AppEnvironment()
        let b = AppEnvironment()
        let goalID = UUID()
        let max = GoalCompletionReportLogic.maxAttempts

        for attempt in 1...max {
            #expect(a.goalCompletionAttempts.increment(goalID) == attempt)
        }
        #expect(b.goalCompletionAttempts.peek(goalID) == 0)
        #expect(b.goalCompletionAttempts.increment(goalID) == 1)

        let exhaustedA = a.goalCompletionAttempts.increment(goalID)
        #expect(exhaustedA > max)
        #expect(b.goalCompletionAttempts.peek(goalID) == 1)
        b.goalCompletionAttempts.reset(goalID)
        #expect(b.goalCompletionAttempts.peek(goalID) == 0)
        #expect(a.goalCompletionAttempts.peek(goalID) == exhaustedA)
    }
}
