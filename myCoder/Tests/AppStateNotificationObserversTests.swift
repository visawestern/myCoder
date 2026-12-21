import Foundation
import Synchronization
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@Suite("Notification ownership during AppState teardown")
struct AppStateNotificationObserversTests {
    @MainActor
    @Test func tearingDownOneStateRemovesOnlyItsRegistrations() throws {
        try #require(TestRunDetector.isRunningTests)
        let aCount = Mutex(0)
        let bCount = Mutex(0)
        let name = Notification.Name(UUID().uuidString)
        var a: AppState? = AppState(defaults: TestDefaults("observer-owner-a"),
                                    databaseBridge: DatabaseBridge(db: .createInMemory()))
        let b = AppState(defaults: TestDefaults("observer-owner-b"),
                         databaseBridge: DatabaseBridge(db: .createInMemory()))
        // Retain the group past its state's lifetime to test the actual
        // AppState.deinit cleanup rather than relying on the group's deinit.
        let aGroup = try #require(a?.notificationObservers)
        aGroup.add(forName: name, queue: nil) { _ in aCount.withLock { $0 += 1 } }
        b.notificationObservers.add(forName: name, queue: nil) { _ in bCount.withLock { $0 += 1 } }

        NotificationCenter.default.post(name: name, object: nil)
        #expect(aCount.withLock { $0 } == 1)
        #expect(bCount.withLock { $0 } == 1)

        a = nil
        withExtendedLifetime((aGroup, b)) {
            NotificationCenter.default.post(name: name, object: nil)
        }
        #expect(aCount.withLock { $0 } == 1)
        #expect(bCount.withLock { $0 } == 2)
    }

    @Test func lastReferenceReleasedOffActorUnregistersSynchronously() async {
        let count = Mutex(0)
        let name = Notification.Name(UUID().uuidString)
        await Task.detached {
            var group: AppStateNotificationObservers? = AppStateNotificationObservers()
            group?.add(forName: name, queue: nil) { _ in count.withLock { $0 += 1 } }
            NotificationCenter.default.post(name: name, object: nil)
            #expect(count.withLock { $0 } == 1)
            group = nil
            NotificationCenter.default.post(name: name, object: nil)
            #expect(count.withLock { $0 } == 1)
        }.value
    }
}
