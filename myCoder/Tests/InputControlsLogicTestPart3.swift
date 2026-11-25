import Testing
import Foundation
@testable import myCoder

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

    @Test("migrateLegacyAccessLevel plan mode returns askBeforeChanges")
    func migratePlanMode() {
        let level = AccessLevelPermissionLogic.migrateLegacyAccessLevel(raw: "Plan mode")
        #expect(level == .askBeforeChanges)
    }

    @Test("migrateLegacyAccessLevel valid raw values map correctly")
    func migrateValidRawValues() {
        let ask = AccessLevelPermissionLogic.migrateLegacyAccessLevel(raw: "Ask before changes")
        #expect(ask == .askBeforeChanges)

        let edit = AccessLevelPermissionLogic.migrateLegacyAccessLevel(raw: "Edit automatically")
        #expect(edit == .editAutomatically)

        let full = AccessLevelPermissionLogic.migrateLegacyAccessLevel(raw: "Full access")
        #expect(full == .fullAccess)
    }

    @Test("migrateLegacyAccessLevel unknown raw falls back to askBeforeChanges")
    func migrateUnknownRaw() {
        let level = AccessLevelPermissionLogic.migrateLegacyAccessLevel(raw: "Something else")
        #expect(level == .askBeforeChanges)
    }

    @Test("shouldSwitchToPlanAgent returns true for Plan mode")
    func shouldSwitchToPlanAgentTrue() {
        #expect(AccessLevelPermissionLogic.shouldSwitchToPlanAgent(legacyRaw: "Plan mode"))
    }

    @Test("shouldSwitchToPlanAgent returns false for non-plan modes")
    func shouldSwitchToPlanAgentFalse() {
        #expect(!AccessLevelPermissionLogic.shouldSwitchToPlanAgent(legacyRaw: "Ask before changes"))
        #expect(!AccessLevelPermissionLogic.shouldSwitchToPlanAgent(legacyRaw: "Edit automatically"))
        #expect(!AccessLevelPermissionLogic.shouldSwitchToPlanAgent(legacyRaw: "Full access"))
        #expect(!AccessLevelPermissionLogic.shouldSwitchToPlanAgent(legacyRaw: ""))
    }
}
