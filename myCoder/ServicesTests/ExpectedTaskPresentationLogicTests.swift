import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("ExpectedTask presentation")
struct ExpectedTaskPresentationLogicTests {

    private func task(_ text: String = "Do it",
                      status: ExpectedTask.Status = .pending) -> ExpectedTask {
        ExpectedTask(sessionID: "s1", text: text, status: status)
    }

    @Test("every status has its own label key")
    func labels() {
        let keys = ExpectedTask.Status.allCases.map(ExpectedTaskPresentationLogic.labelKey(for:))
        #expect(Set(keys).count == ExpectedTask.Status.allCases.count)
    }

    @Test("every status has an icon and a tone")
    func icons() {
        for status in ExpectedTask.Status.allCases {
            #expect(!ExpectedTaskPresentationLogic.icon(for: status).isEmpty)
            #expect(!ExpectedTaskPresentationLogic.tone(for: status).isEmpty)
        }
    }

    @Test("the title is the first non-empty line, capped")
    func title() {
        #expect(ExpectedTaskPresentationLogic.title(for: task("\n\n First line \nsecond"))
            == "First line")
        let long = String(repeating: "a", count: 200)
        let capped = ExpectedTaskPresentationLogic.title(for: task(long))
        #expect(capped.count == 80)
        #expect(capped.hasSuffix("…"))
        #expect(ExpectedTaskPresentationLogic.title(for: task("   ")) == "(empty)")
    }

    @Test("an empty reason is not shown")
    func reason() {
        #expect(ExpectedTaskPresentationLogic.reasonText(for: task()) == nil)
        var withReason = task()
        withReason.reason = "  overlap  "
        #expect(ExpectedTaskPresentationLogic.reasonText(for: withReason) == "overlap")
    }

    @Test("conflict files win over targets and the list is compacted")
    func files() {
        #expect(ExpectedTaskPresentationLogic.filesText(for: task()) == nil)
        var withTargets = task()
        withTargets.targetFiles = ["a", "b"]
        withTargets.conflictFiles = ["c"]
        #expect(ExpectedTaskPresentationLogic.filesText(for: withTargets) == "c")

        var many = task()
        many.targetFiles = ["a", "b", "c", "d", "e"]
        #expect(ExpectedTaskPresentationLogic.filesText(for: many) == "a, b, c +2")
    }

    @Test("terminal tasks are not actionable")
    func actionable() {
        #expect(ExpectedTaskPresentationLogic.isActionable(task(status: .pending)))
        #expect(!ExpectedTaskPresentationLogic.isActionable(task(status: .done)))
        #expect(!ExpectedTaskPresentationLogic.isActionable(task(status: .cancelled)))
    }
}
