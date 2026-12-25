import Foundation
import Testing
import MyCoderServices
@testable import MyCoderUI

/// Numeric receipt lifecycle only. Production native/SQL events are tested
/// separately; this does not claim an ordinary mounted 300-second release.
@MainActor
@Suite("Passive idle diagnostic receipt")
struct PassiveIdleDiagnosticReceiptTests {
    @Test("Default-off capture retains only bounded exact latest-event counts and clears on source or owner change")
    func localCaptureLifecycle() throws {
        let runtime = PassiveStructuralPanelRuntime()
        #expect(runtime.idleDiagnosticReceipt == nil)
        let missingScope = runtime.beginIdleDiagnosticCapture()
        #expect(!missingScope)
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "synthetic-diagnostic",
                                                displayGeneration: UUID())
        runtime.enter(.init(owner: owner, projectRoot: "/synthetic", hydrationVisitID: UUID()))
        #expect(runtime.idleDiagnosticReceipt == nil)
        let enabled = runtime.beginIdleDiagnosticCapture()
        #expect(enabled && runtime.idleDiagnosticReceipt?.armCount == 0)
        let first = UUID(), current = UUID(), revision = UUID()
        let now = ContinuousClock.now
        runtime.idleDiagnosticCapture?.recordArm(ticketID: first, due: now.advanced(by: .seconds(300)), groupCount: 2)
        let rearmed = now.advanced(by: .seconds(5))
        runtime.idleDiagnosticCapture?.recordArm(ticketID: current, due: rearmed.advanced(by: .seconds(300)), groupCount: 1)
        #expect(runtime.idleDiagnosticReceipt?.armCount == 2 && runtime.idleDiagnosticReceipt?.armedGroupCount == 1)
        runtime.idleDiagnosticCapture?.recordClaim(ticketID: first, now: rearmed.advanced(by: .seconds(300)), groupCount: 2)
        #expect(runtime.idleDiagnosticReceipt?.elapsedAtClaim == nil)
        runtime.idleDiagnosticCapture?.recordClaim(ticketID: current, now: rearmed.advanced(by: .seconds(300)), groupCount: 1)
        #expect(runtime.idleDiagnosticReceipt?.elapsedAtClaim == Duration.seconds(300))
        #expect(runtime.idleDiagnosticReceipt?.claimedGroupCount == 1)
        runtime.idleDiagnosticCapture?.recordPrepared(correctionRevision: revision, hiddenRows: 2)
        runtime.idleDiagnosticCapture?.recordAcknowledged(correctionRevision: UUID())
        #expect(runtime.idleDiagnosticReceipt?.nativeAcknowledged == false)
        runtime.idleDiagnosticCapture?.recordRelease(correctionRevision: revision, before: 2, after: 0, released: 2)
        #expect(runtime.idleDiagnosticReceipt?.releaseAttempts.isEmpty == true)
        runtime.idleDiagnosticCapture?.recordAcknowledged(correctionRevision: revision)
        runtime.idleDiagnosticCapture?.recordRelease(correctionRevision: revision, before: 1, after: 0, released: 1)
        runtime.idleDiagnosticCapture?.recordRelease(correctionRevision: revision, before: 1, after: 0, released: 1)
        runtime.idleDiagnosticCapture?.recordRelease(correctionRevision: revision, before: 99, after: 0, released: 99)
        let receipt = try #require(runtime.idleDiagnosticReceipt)
        #expect(receipt.preparedHiddenRows == 2 && receipt.nativeAcknowledged)
        #expect(receipt.releaseAttempts.count == 2 && receipt.releaseAttempts.map(\.released) == [1, 1])
        let stopped = runtime.endIdleDiagnosticCapture()
        #expect(stopped == receipt && runtime.idleDiagnosticReceipt == nil)
        let enabledAgain = runtime.beginIdleDiagnosticCapture()
        #expect(enabledAgain)
        runtime.sourceChanged()
        #expect(runtime.idleDiagnosticReceipt == nil)
        let enabledAfterSource = runtime.beginIdleDiagnosticCapture()
        #expect(enabledAfterSource)
        runtime.enter(nil)
        #expect(runtime.idleDiagnosticReceipt == nil)
    }
}
