import Foundation
import Testing
@testable import MyCoderUI

/// Exercise the actual action called by both ContentView settings controls.
/// This is receipt/callback behavior, not an assertion about SwiftUI source
/// text, native click delivery, key-window focus or overlay hit testing.
@MainActor
@Suite("Settings dismissal action — exact presentation ownership")
struct WorkspaceSettingsDismissActionTests {
    private struct SceneIdentity {
        let owner = UUID()
        let presentation = UUID()
        let localVisit = UUID()
        let backend = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        let scope = WorkspaceSceneSelectionScope(projectID: "fixture-project", projectPath: "/fixture/project",
            chatID: "fixture-caf\u{e9}", chatDirectory: "/fixture/project")

        func receipt(owner: UUID? = nil, presentation: UUID? = nil, localVisit: UUID? = nil,
                     backend: WorkspaceSceneBackendVisit? = nil,
                     scope: WorkspaceSceneSelectionScope? = nil) -> WorkspaceActivePresentationReceipt {
            .scene(ownerID: owner ?? self.owner, presentationID: presentation ?? self.presentation,
                localVisitID: localVisit ?? self.localVisit, backendVisit: backend ?? self.backend,
                backendScope: scope ?? self.scope)
        }
    }

    @MainActor
    private final class Fixture {
        var visible = true
        var current: WorkspaceActivePresentationReceipt?
        var dismissals = 0

        init(current: WorkspaceActivePresentationReceipt?) { self.current = current }

        func action(for captured: WorkspaceActivePresentationReceipt) -> WorkspaceSettingsDismissAction {
            WorkspaceSettingsDismissAction(captured: captured, current: { self.current }, dismiss: {
                self.visible = false
                self.dismissals += 1
            })
        }
    }

    @Test("The original direct or exact scene receipt dismisses the live settings flag", arguments: [false, true])
    func currentReceiptDismisses(scene: Bool) {
        let receipt: WorkspaceActivePresentationReceipt = scene ? SceneIdentity().receipt() : .direct
        let fixture = Fixture(current: receipt)
        let action = fixture.action(for: receipt)
        #expect(fixture.visible && fixture.dismissals == 0)
        #expect(action.perform())
        #expect(!fixture.visible && fixture.dismissals == 1)
    }

    @Test("A retired settings callback cannot dismiss a peer, new visit, byte alias or unavailable presentation")
    func replacedReceiptCannotDismiss() {
        let identity = SceneIdentity()
        let original = identity.receipt()
        let alias = WorkspaceSceneSelectionScope(projectID: identity.scope.projectID, projectPath: identity.scope.projectPath,
            chatID: identity.scope.chatID?.decomposedStringWithCanonicalMapping, chatDirectory: identity.scope.chatDirectory)
        #expect(identity.scope.chatID == alias.chatID && identity.scope != alias)
        let replacements: [WorkspaceActivePresentationReceipt?] = [
            nil, .direct,
            identity.receipt(owner: UUID()),
            identity.receipt(presentation: UUID()),
            identity.receipt(localVisit: UUID()),
            identity.receipt(backend: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)),
            identity.receipt(backend: .init(projectOwnershipEpoch: identity.backend.projectOwnershipEpoch,
                                            chatOwnershipEpoch: 2)),
            identity.receipt(scope: alias)
        ]
        for replacement in replacements {
            let fixture = Fixture(current: original)
            let oldAction = fixture.action(for: original)
            fixture.current = replacement
            #expect(!oldAction.perform())
            #expect(fixture.visible && fixture.dismissals == 0)
            if let replacement {
                let currentAction = fixture.action(for: replacement)
                #expect(currentAction.perform())
                #expect(!fixture.visible && fixture.dismissals == 1)
            }
        }
    }

    @Test("The direct callback also refuses a later scene or unavailable receipt")
    func directCannotDismissReplacement() {
        let fixture = Fixture(current: .direct)
        let oldAction = fixture.action(for: .direct)
        fixture.current = SceneIdentity().receipt()
        #expect(!oldAction.perform())
        fixture.current = nil
        #expect(!oldAction.perform())
        #expect(fixture.visible && fixture.dismissals == 0)
    }
}
