import Foundation
import SwiftUI
import Testing
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("Passive structural idle wake ownership")
struct PassiveStructuralIdleWakeTests {
    @Test("Idle trim release authority is distinct from an ordinary correction and cannot survive source invalidation")
    func separateIdleCorrectionAuthority() throws {
        let runtime = PassiveStructuralPanelRuntime()
        let bridge = DatabaseBridge(db: DatabaseManager.createInMemory(),
                                    projectHomeDirectory: URL(fileURLWithPath: "/synthetic-wake"))
        let database = try #require(PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge))
        defer { withExtendedLifetime(bridge) {} }
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "synthetic-idle-trim",
                                                displayGeneration: UUID())
        runtime.enter(.init(owner: owner, projectRoot: "/synthetic", hydrationVisitID: UUID()))
        runtime.reconcileIdleEncounterDatabase(database)
        let visit = PassiveStructuralIdleDeadline.Visit(owner: owner, projectRoot: "/synthetic",
                                                        sourceRevision: runtime.sourceRevision,
                                                        attachmentID: UUID())
        let publication = PassiveStructuralIdleDeadline.Publication(
            visit: visit, presentationRevision: UUID(), interactionID: UUID(), presentedIDs: ["u0", "a0", "u1"])
        let authority = PassiveStructuralPanelRuntime.IdleAuthority(
            publication: publication, viewportEpoch: 9, panelInteractionID: runtime.interactionID, database: database)
        let stamp = PassiveStructuralPanelRuntime.Stamp(owner: owner, revision: UUID(),
                                                         layoutRevision: runtime.sourceRevision,
                                                         projectRoot: "/synthetic")
        runtime.expectCorrection(stamp)
        #expect(runtime.expectedIdleTrimStamp == nil)
        runtime.expectedIdleTrimStamp = stamp
        runtime.pendingIdlePoolRelease = .init(stamp: stamp, removedDisplayIDs: ["u0", "a0"],
                                               panelInteractionID: runtime.interactionID, oldAuthority: authority)
        // Loss of the optional release record cannot accidentally turn the
        // still-pending idle correction into an ordinary one.
        runtime.cancelIdle(keepEncounters: true)
        #expect(runtime.pendingIdlePoolRelease == nil)
        #expect(runtime.expectedIdleTrimStamp == stamp)
        runtime.sourceChanged()
        #expect(runtime.expectedIdleTrimStamp == nil)
        #expect(runtime.expectedCorrection == nil)

        // Defend against an orphaned idle mark even if another failure has
        // already removed its correction record.
        runtime.expectedIdleTrimStamp = stamp
        runtime.sourceChanged()
        #expect(runtime.expectedIdleTrimStamp == nil)
        #expect(runtime.expectedCorrection == nil)
    }

    @Test("Only one monotonic wake; actual panel interaction and source change cancel it without retaining timer")
    func localWakeCancellation() async throws {
        let runtime = PassiveStructuralPanelRuntime()
        let bridge = DatabaseBridge(db: DatabaseManager.createInMemory(),
                                    projectHomeDirectory: URL(fileURLWithPath: "/synthetic-wake"))
        let database = try #require(PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge))
        defer { withExtendedLifetime(bridge) {} }
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "synthetic-idle-wake",
                                                displayGeneration: UUID())
        runtime.enter(.init(owner: owner, projectRoot: "/synthetic",
                            hydrationVisitID: UUID()))
        runtime.reconcileIdleEncounterDatabase(database)
        let visit = PassiveStructuralIdleDeadline.Visit(owner: owner, projectRoot: "/synthetic",
                                                        sourceRevision: runtime.sourceRevision,
                                                        attachmentID: UUID())
        let publication = PassiveStructuralIdleDeadline.Publication(
            visit: visit, presentationRevision: UUID(), interactionID: UUID(),
            presentedIDs: ["u0", "a0", "u1", "a1"])
        runtime.idleDeadline.noteEncounter(visit: visit, observedGroupIDs: ["u0"])
        let now = ContinuousClock().now
        let firstPending = runtime.idleDeadline.beginIdle(
            publication: publication, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true, now: now)
        let first = try #require(firstPending)
        let authority = PassiveStructuralPanelRuntime.IdleAuthority(
            publication: publication, viewportEpoch: 7, panelInteractionID: runtime.interactionID, database: database)
        var wake: UUID?
        let signal = Binding<UUID?>(get: { wake }, set: { wake = $0 })
        runtime.scheduleIdleWake(ticket: first, authority: authority, signal: signal)
        let actualTask = try #require(runtime.idleWakeTask)
        runtime.scheduleIdleWake(ticket: first, authority: authority, signal: signal)
        #expect(!actualTask.isCancelled)
        #expect(runtime.idleTicket == first)
        #expect(runtime.idleAuthority == authority)
        runtime.noteInteraction()
        #expect(actualTask.isCancelled)
        #expect(runtime.idleWakeTask == nil)
        #expect(runtime.idleReadTask == nil)
        #expect(runtime.idleTicket == nil)
        #expect(runtime.idleAuthority == nil)
        await actualTask.value
        #expect(wake == nil)

        // Genuine later bottom can start a fresh deadline within the same
        // visit, but a canonical source publication invalidates even its
        // earlier encounter authority and cancels the existing task.
        let updated = PassiveStructuralIdleDeadline.Publication(
            visit: visit, presentationRevision: publication.presentationRevision, interactionID: UUID(),
            presentedIDs: publication.presentedIDs)
        let secondPending = runtime.idleDeadline.beginIdle(
            publication: updated, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true,
            now: now.advanced(by: .seconds(1)))
        let second = try #require(secondPending)
        #expect(second.id != first.id)
        #expect(second.due == first.due.advanced(by: .seconds(1)))
        let nextAuthority = PassiveStructuralPanelRuntime.IdleAuthority(
            publication: updated, viewportEpoch: 8, panelInteractionID: runtime.interactionID, database: database)
        runtime.scheduleIdleWake(ticket: second, authority: nextAuthority, signal: signal)
        let secondTask = try #require(runtime.idleWakeTask)
        runtime.sourceChanged()
        #expect(secondTask.isCancelled)
        #expect(runtime.idleTicket == nil)
        let oldVisit = runtime.idleDeadline.beginIdle(
            publication: updated, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true,
            now: now.advanced(by: .seconds(300)))
        #expect(oldVisit == nil)
        await secondTask.value
        #expect(wake == nil)
    }

    @Test("Stale disappearance cannot cancel a newer mount's wake; actual current closure cancels both owned work and encounter state")
    func exactSceneDisappearanceCancelsWake() async throws {
        let runtime = PassiveStructuralPanelRuntime()
        let bridge = DatabaseBridge(db: DatabaseManager.createInMemory(),
                                    projectHomeDirectory: URL(fileURLWithPath: "/synthetic-wake"))
        let database = try #require(PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge))
        defer { withExtendedLifetime(bridge) {} }
        let sceneID = UUID()
        let chatID = "synthetic-idle-close"
        let root = "/synthetic"
        let oldOwner = ChatTurnDisplayPolicy.Owner(windowID: sceneID, chatID: chatID, displayGeneration: UUID())
        let newOwner = ChatTurnDisplayPolicy.Owner(windowID: sceneID, chatID: chatID, displayGeneration: UUID())
        let oldScope = PassiveStructuralPanelRuntime.Scope(owner: oldOwner, projectRoot: root, hydrationVisitID: UUID())
        let newScope = PassiveStructuralPanelRuntime.Scope(owner: newOwner, projectRoot: root,
                                                          hydrationVisitID: oldScope.hydrationVisitID)
        let now = ContinuousClock().now
        var wake: UUID?
        let signal = Binding<UUID?>(get: { wake }, set: { wake = $0 })

        runtime.enter(oldScope)
        runtime.reconcileIdleEncounterDatabase(database)
        let oldVisit = PassiveStructuralIdleDeadline.Visit(owner: oldOwner, projectRoot: root,
                                                           sourceRevision: runtime.sourceRevision, attachmentID: UUID())
        let oldPublication = PassiveStructuralIdleDeadline.Publication(
            visit: oldVisit, presentationRevision: UUID(), interactionID: UUID(), presentedIDs: ["u0", "a0", "tail"])
        runtime.idleDeadline.noteEncounter(visit: oldVisit, observedGroupIDs: ["u0"])
        let oldPending = runtime.idleDeadline.beginIdle(
            publication: oldPublication, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true, now: now)
        let oldTicket = try #require(oldPending)
        runtime.scheduleIdleWake(ticket: oldTicket, authority: .init(
            publication: oldPublication, viewportEpoch: 1, panelInteractionID: runtime.interactionID, database: database), signal: signal)
        let oldTask = try #require(runtime.idleWakeTask)

        // A new display generation can mount before SwiftUI calls the old
        // disappearance callback. The old timer must be canceled, not inherited.
        runtime.enter(newScope)
        runtime.reconcileIdleEncounterDatabase(database)
        #expect(oldTask.isCancelled)
        let newVisit = PassiveStructuralIdleDeadline.Visit(owner: newOwner, projectRoot: root,
                                                           sourceRevision: runtime.sourceRevision, attachmentID: UUID())
        let newPublication = PassiveStructuralIdleDeadline.Publication(
            visit: newVisit, presentationRevision: UUID(), interactionID: UUID(), presentedIDs: ["u0", "a0", "tail"])
        let inherited = runtime.idleDeadline.beginIdle(
            publication: newPublication, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true, now: now)
        #expect(inherited == nil)
        runtime.idleDeadline.noteEncounter(visit: newVisit, observedGroupIDs: ["u0"])
        let newPending = runtime.idleDeadline.beginIdle(
            publication: newPublication, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true, now: now)
        let newTicket = try #require(newPending)
        runtime.scheduleIdleWake(ticket: newTicket, authority: .init(
            publication: newPublication, viewportEpoch: 2, panelInteractionID: runtime.interactionID, database: database), signal: signal)
        let newTask = try #require(runtime.idleWakeTask)

        runtime.disappear(expectedOwner: oldOwner)
        #expect(runtime.scope == newScope)
        #expect(runtime.idleTicket == newTicket)
        #expect(!newTask.isCancelled)
        runtime.disappear(expectedOwner: newOwner)
        #expect(runtime.scope == nil)
        #expect(runtime.idleTicket == nil)
        #expect(runtime.idleAuthority == nil)
        #expect(runtime.idleWakeTask == nil)
        #expect(runtime.idleReadTask == nil)
        #expect(newTask.isCancelled)
        let closed = runtime.idleDeadline.beginIdle(
            publication: newPublication, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true, now: newTicket.due)
        #expect(closed == nil)
        await oldTask.value
        await newTask.value
        #expect(wake == nil)
    }

    @Test("Same bridge and identical restored synthetic rows cannot inherit idle encounters across prepared database generations")
    func databaseGenerationInvalidatesIdleEncounter() async throws {
        let runtime = PassiveStructuralPanelRuntime()
        let manager = DatabaseManager.createInMemory()
        try #require(manager.isInMemory && manager.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: manager, projectHomeDirectory: URL(fileURLWithPath: "/synthetic-idle-db"))
        let chat = "synthetic-generation-reset"
        let root = "/synthetic-idle-db"
        func populate() throws {
            try manager.insertProject(id: "fixture", name: "Fictional", path: root)
            try manager.insertSession(id: chat, projectId: "fixture", title: "Fictional", directory: "")
            try manager.insertMessage(id: "u0", sessionId: chat, role: "user", content: "Question", isFinished: true)
            try manager.insertMessage(id: "a0", sessionId: chat, role: "assistant", content: "Answer", isFinished: true)
        }
        try populate()
        let original = try manager.getMessagesBySession(sessionId: chat)
        let originalIDs = original.map(\.id)
        let originalContent = original.map(\.content)
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
        runtime.enter(.init(owner: owner, projectRoot: root, hydrationVisitID: UUID()))
        let visit = PassiveStructuralIdleDeadline.Visit(owner: owner, projectRoot: root,
                                                        sourceRevision: runtime.sourceRevision, attachmentID: UUID())
        let publication = PassiveStructuralIdleDeadline.Publication(
            visit: visit, presentationRevision: UUID(), interactionID: UUID(), presentedIDs: originalIDs)
        let firstDatabase = try #require(PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge))
        runtime.reconcileIdleEncounterDatabase(firstDatabase)
        runtime.idleDeadline.noteEncounter(visit: visit, observedGroupIDs: ["u0"])
        let now = ContinuousClock.now
        let oldPending = runtime.idleDeadline.beginIdle(
            publication: publication, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true, now: now)
        let oldTicket = try #require(oldPending)
        var wake: UUID?
        let signal = Binding<UUID?>(get: { wake }, set: { wake = $0 })
        runtime.scheduleIdleWake(ticket: oldTicket, authority: .init(
            publication: publication, viewportEpoch: 1, panelInteractionID: runtime.interactionID,
            database: firstDatabase), signal: signal)
        let task = try #require(runtime.idleWakeTask)

        // Actual private in-memory connection replacement, not real app
        // data or a file reset. Restore identical rows into the new schema.
        manager.disconnectForReset()
        #expect(PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge) == nil)
        manager.reopenAfterReset()
        try populate()
        let after = try manager.getMessagesBySession(sessionId: chat)
        #expect(after.map(\.id) == originalIDs)
        #expect(after.map(\.content) == originalContent)
        let secondDatabase = try #require(PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge))
        #expect(secondDatabase.bridgeIdentity == firstDatabase.bridgeIdentity)
        #expect(secondDatabase.generation != firstDatabase.generation)
        #expect(!firstDatabase.matches(bridge))
        #expect(secondDatabase.matches(bridge))
        runtime.reconcileIdleEncounterDatabase(secondDatabase)
        #expect(task.isCancelled)
        #expect(runtime.idleTicket == nil)
        let inherited = runtime.idleDeadline.beginIdle(
            publication: publication, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true, now: oldTicket.due)
        #expect(inherited == nil)
        await task.value
        #expect(wake == nil)

        // While away, no ticket is pending but a same-visit encounter can
        // survive normal reader movement. A later DB replacement must
        // discard that retained encounter as well.
        runtime.idleDeadline.noteEncounter(visit: visit, observedGroupIDs: ["u0"])
        runtime.cancelIdle(keepEncounters: true)
        #expect(runtime.idleTicket == nil)
        manager.disconnectForReset()
        manager.reopenAfterReset()
        try populate()
        let thirdDatabase = try #require(PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge))
        #expect(thirdDatabase.generation != secondDatabase.generation)
        runtime.reconcileIdleEncounterDatabase(thirdDatabase)
        let awayInherited = runtime.idleDeadline.beginIdle(
            publication: publication, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true, now: oldTicket.due)
        #expect(awayInherited == nil)
        runtime.idleDeadline.noteEncounter(visit: visit, observedGroupIDs: ["u0"])
        let freshPending = runtime.idleDeadline.beginIdle(
            publication: publication, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true, now: oldTicket.due)
        let freshTicket = try #require(freshPending)
        #expect(freshTicket.due == oldTicket.due.advanced(by: .seconds(300)))
        #expect(freshTicket.id != oldTicket.id)
        let foreignBridge = DatabaseBridge(db: manager, projectHomeDirectory: URL(fileURLWithPath: root))
        let foreign = try #require(PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: foreignBridge))
        #expect(foreign.generation == thirdDatabase.generation)
        #expect(foreign.bridgeIdentity != thirdDatabase.bridgeIdentity)
        runtime.reconcileIdleEncounterDatabase(foreign)
        let foreignInherited = runtime.idleDeadline.beginIdle(
            publication: publication, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: true, now: freshTicket.due)
        #expect(foreignInherited == nil)
        runtime.cancelIdle(keepEncounters: false)
    }

    @Test("Prepared generation replacement between idle body and native acknowledgement cannot authorize hidden rows")
    func idleNativeAckRejectsChangedGeneration() throws {
        let runtime = PassiveStructuralPanelRuntime()
        let manager = DatabaseManager.createInMemory()
        try #require(manager.isInMemory && manager.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: manager, projectHomeDirectory: URL(fileURLWithPath: "/synthetic-ack"))
        let database = try #require(PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge))
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "synthetic-ack",
                                                displayGeneration: UUID())
        runtime.enter(.init(owner: owner, projectRoot: "/synthetic-ack", hydrationVisitID: UUID()))
        runtime.reconcileIdleEncounterDatabase(database)
        let publication = PassiveStructuralIdleDeadline.Publication(
            visit: .init(owner: owner, projectRoot: "/synthetic-ack", sourceRevision: runtime.sourceRevision,
                         attachmentID: UUID()), presentationRevision: UUID(), interactionID: UUID(),
            presentedIDs: ["u0", "a0", "tail"])
        let stamp = PassiveStructuralPanelRuntime.Stamp(owner: owner, revision: UUID(),
                                                         layoutRevision: runtime.sourceRevision,
                                                         projectRoot: "/synthetic-ack")
        runtime.expectCorrection(stamp)
        runtime.expectedIdleTrimStamp = stamp
        runtime.pendingIdlePoolRelease = .init(stamp: stamp, removedDisplayIDs: ["u0", "a0"],
                                               panelInteractionID: runtime.interactionID,
                                               oldAuthority: .init(publication: publication, viewportEpoch: 1,
                                                                   panelInteractionID: runtime.interactionID,
                                                                   database: database))
        runtime.validatedCorrectionPublication = stamp
        #expect(runtime.canAcknowledgeIdleTrim(stamp: stamp, bridge: bridge))
        let wrongBridge = DatabaseBridge(db: manager, projectHomeDirectory: URL(fileURLWithPath: "/synthetic-ack"))
        #expect(!runtime.canAcknowledgeIdleTrim(stamp: stamp, bridge: wrongBridge))
        manager.disconnectForReset()
        #expect(!runtime.canAcknowledgeIdleTrim(stamp: stamp, bridge: bridge))
        manager.reopenAfterReset()
        try #require(manager.startupReadReceipt != nil)
        #expect(!runtime.canAcknowledgeIdleTrim(stamp: stamp, bridge: bridge))
        // Existing coordinator's fail-open path discards the stale projection.
        runtime.discardPendingProjection()
        #expect(runtime.expectedIdleTrimStamp == nil)
        #expect(runtime.pendingIdlePoolRelease == nil)
        #expect(runtime.expectedCorrection == nil)
    }
}
