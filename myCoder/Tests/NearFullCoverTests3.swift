import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Третий батч точечных тестов: WorkspaceArchiveVisibility, EngineProfile,
/// ModelSwitchCompactionSnapshot (sessionID в block). Чистая логика.
@Suite("Почти полное покрытие — третий батч")
struct NearFullCoverTests3 {

    @Test("WorkspaceArchiveVisibility: архивные скрыты, выбранный виден")
    func archiveVisibility() {
        let w1 = Workspace(id: "1", name: "A", path: "/tmp/a", tasks: [])
        let w2 = Workspace(id: "2", name: "B", path: "/tmp/b", tasks: [])
        let archived = ProjectRegistryEntry(path: "/tmp/b", archivedAt: Date())
        let all = WorkspaceArchiveVisibilityLogic.visible(
            [w1, w2], registry: [archived], selectedPath: nil)
        #expect(all.map(\.id) == ["1"])
        let withSelected = WorkspaceArchiveVisibilityLogic.visible(
            [w1, w2], registry: [archived], selectedPath: "/tmp/b")
        #expect(withSelected.map(\.id) == ["1", "2"])
    }

    @Test("EngineProfilePreparation.isWindowOffScreen: отрицательный left")
    func windowOffScreen() {
        let off = ["browser": ["window_placement": ["left": -50] as [String: Any]] as [String: Any]]
        let on = ["browser": ["window_placement": ["left": 20] as [String: Any]] as [String: Any]]
        #expect(EngineProfilePreparation.isWindowOffScreen(preferences: off))
        #expect(!EngineProfilePreparation.isWindowOffScreen(preferences: on))
        #expect(!EngineProfilePreparation.isWindowOffScreen(preferences: [:]))
    }

    @Test("ModelSwitchCompactionSnapshotLogic.block: sessionID и NSNull")
    func snapshotBlockSessionID() {
        let notice = ModelSwitchCompactionNotice(
            previousModel: "old", newModel: "new", usedTokens: 100, limitTokens: 50,
            phase: .failed, alternatives: [], summaryMessageID: nil, noticeMessageID: nil,
            error: "boom", sessionID: "session-1"
        )
        let block = ModelSwitchCompactionSnapshotLogic.block(notice)
        #expect(block["sessionID"] as? String == "session-1")
        #expect(block["error"] as? String == "boom")

        let noSession = ModelSwitchCompactionNotice(
            previousModel: "old", newModel: "new", usedTokens: 10, limitTokens: 50,
            phase: .compacted, alternatives: []
        )
        let block2 = ModelSwitchCompactionSnapshotLogic.block(noSession)
        #expect(block2["sessionID"] is NSNull)
        #expect(block2["error"] is NSNull)
    }
}
