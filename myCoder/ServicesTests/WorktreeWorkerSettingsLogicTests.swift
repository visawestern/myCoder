import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Worktree worker settings")
struct WorktreeWorkerSettingsLogicTests {

    @Test("the flag is off when unset (old settings included)")
    func defaultOff() {
        #expect(!WorktreeWorkerSettingsLogic.resolved(enabled: nil))
        #expect(!WorktreeWorkerSettingsLogic.resolved(enabled: false))
        #expect(WorktreeWorkerSettingsLogic.resolved(enabled: true))
    }

    @Test("launch needs the flag and a free slot")
    func canLaunch() {
        #expect(!WorktreeWorkerSettingsLogic.canLaunch(enabled: nil, maxParallel: 3, runningWorkers: 0))
        #expect(!WorktreeWorkerSettingsLogic.canLaunch(enabled: false, maxParallel: 3, runningWorkers: 0))
        #expect(WorktreeWorkerSettingsLogic.canLaunch(enabled: true, maxParallel: 3, runningWorkers: 2))
        #expect(!WorktreeWorkerSettingsLogic.canLaunch(enabled: true, maxParallel: 3, runningWorkers: 3))
        // A degenerate cap still lets one worker run.
        #expect(WorktreeWorkerSettingsLogic.canLaunch(enabled: true, maxParallel: 0, runningWorkers: 0))
    }
}
