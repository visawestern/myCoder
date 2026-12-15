import Testing
import Foundation
@testable import MyCoderCore

@MainActor
@Suite("AccessLevelPermissionLogic")
struct AccessLevelPermissionLogicCoverageTests {

    @Test("permissionPatch for askBeforeChanges returns edit=ask")
    func permissionPatchAskBeforeChanges() {
        let patch = AccessLevelPermissionLogic.permissionPatch(for: .askBeforeChanges)
        #expect(patch["edit"] as? String == "ask")
        #expect(patch.count == 1)
    }

    @Test("permissionPatch for editAutomatically returns edit=allow and asks outside the project")
    func permissionPatchEditAutomatically() {
        let patch = AccessLevelPermissionLogic.permissionPatch(for: .editAutomatically)
        #expect(patch["edit"] as? String == "allow")
        #expect(patch["external_directory"] as? String == "ask")
        #expect(patch.count == 2)
    }

    @Test("permissionPatch for fullAccess returns all permissions")
    func permissionPatchFullAccess() {
        let patch = AccessLevelPermissionLogic.permissionPatch(for: .fullAccess)
        #expect(patch["edit"] as? String == "allow")
        #expect(patch["bash"] as? String == "allow")
        #expect(patch["webfetch"] as? String == "allow")
        #expect(patch["external_directory"] as? String == "allow")
        #expect(patch.count == 4)
    }

    @Test("accessLevel from nil permissions returns askBeforeChanges")
    func accessLevelNilReturnsAsk() {
        let level = AccessLevelPermissionLogic.accessLevel(from: nil)
        #expect(level == .askBeforeChanges)
    }

    @Test("accessLevel from empty permissions returns askBeforeChanges")
    func accessLevelEmptyReturnsAsk() {
        let level = AccessLevelPermissionLogic.accessLevel(from: [:])
        #expect(level == .askBeforeChanges)
    }

    @Test("accessLevel with edit=allow only returns editAutomatically")
    func accessLevelEditOnly() {
        let level = AccessLevelPermissionLogic.accessLevel(from: ["edit": "allow"])
        #expect(level == .editAutomatically)
    }

    @Test("accessLevel with edit=allow and bash=allow returns fullAccess")
    func accessLevelEditAndBash() {
        let level = AccessLevelPermissionLogic.accessLevel(from: ["edit": "allow", "bash": "allow"])
        #expect(level == .fullAccess)
    }

    @Test("accessLevel with edit=ask returns askBeforeChanges")
    func accessLevelEditAsk() {
        let level = AccessLevelPermissionLogic.accessLevel(from: ["edit": "ask"])
        #expect(level == .askBeforeChanges)
    }

}
