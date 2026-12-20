import Foundation
import Observation
import Synchronization
import Testing
import MyCoderCore
import MyCoderStorage
@testable import myCoder

@MainActor
@Suite("Storage reset warnings are observed only by their presentation consumers")
struct StorageResetPresentationTests {
    private final class Counter: Sendable {
        private let calls = Mutex(0)
        var count: Int { calls.withLock { $0 } }
        func increment() { calls.withLock { $0 += 1 } }
    }

    @Test func observedWarningDoesNotInvalidateAnUnrelatedFieldOrOwner() {
        let presentation = PresentationState()
        let other = PresentationState()
        let warningChanges = Counter()
        let settingsChanges = Counter()
        let otherChanges = Counter()
        let startsIncomplete = withObservationTracking {
            presentation.storageResetObservation.isIncomplete
        } onChange: {
            warningChanges.increment()
        }
        #expect(!startsIncomplete)
        withObservationTracking {
            _ = presentation.showSettings
        } onChange: {
            settingsChanges.increment()
        }
        withObservationTracking {
            _ = other.storageResetObservation.isIncomplete
        } onChange: {
            otherChanges.increment()
        }

        presentation.showSearch = true
        #expect(warningChanges.count == 0)
        let home = URL(fileURLWithPath: "/synthetic-storage-notice", isDirectory: true)
        let plan = StorageResetLogic.plan(for: .appCacheOnly, homeDirectory: home)
        let observedFailure = StorageResetLogic.executeObservingFailures(
            plan,
            databasePath: MyCoderPaths.globalDatabaseURL(homeDirectory: home).path,
            remove: { _ in },
            reopen: { throw CocoaError(.fileWriteNoPermission) }
        )
        presentation.storageResetObservation = presentation.storageResetObservation.applying(observedFailure, for: .appCacheOnly)

        #expect(warningChanges.count == 1)
        #expect(presentation.storageResetObservation.isIncomplete)
        #expect(settingsChanges.count == 0)
        #expect(otherChanges.count == 0)
        #expect(!other.storageResetObservation.isIncomplete)
        presentation.showSettings = true
        #expect(settingsChanges.count == 1)
    }
}
