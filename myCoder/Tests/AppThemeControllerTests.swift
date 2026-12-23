import Combine
import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
@Suite("One process appearance shared by workspace windows", .serialized)
struct AppThemeControllerTests {
    @MainActor
    private final class ControlledMinute {
        let readiness = AsyncStream<Int>.makeStream()
        private(set) var waits = 0
        var desiredTheme: AppTheme = .lightGlass
        var applied: [AppTheme] = []
        private var pending: CheckedContinuation<Void, Never>?
        private var isFinished = false

        func wait() async throws {
            try #require(!isFinished, "retired timer must not wait again")
            try #require(pending == nil, "an extra automatic timer started")
            await withCheckedContinuation {
                pending = $0
                waits += 1
                readiness.continuation.yield(waits)
            }
        }

        func finish() {
            isFinished = true
            readiness.continuation.finish()
            fire()
        }

        func fire() {
            let waiting = pending
            pending = nil
            waiting?.resume()
        }
    }

    @Test("Saved Auto applies at launch, reselecting Auto keeps one timer, manual cancels a pending tick",
          .timeLimit(.minutes(1)))
    func automaticThemeUsesOneTimer() async throws {
        let defaults = TestDefaults("process-theme-timer")
        defaults.set("automatic", forKey: "com.mycoder.themeMode")
        defaults.set("Dark", forKey: "com.mycoder.theme")
        let clock = ControlledMinute()
        let controller = AppThemeController(
            defaults: defaults,
            resolveAutomaticTheme: { clock.desiredTheme },
            waitForMinute: { try await clock.wait() },
            applyPalette: { clock.applied.append($0) }
        )
        defer {
            controller.setMode(.manual)
            clock.finish()
        }
        var readiness = clock.readiness.stream.makeAsyncIterator()

        controller.start()
        controller.start()
        controller.setMode(.automatic)
        let wait1 = await readiness.next()
        try #require(wait1 == 1)
        #expect(clock.applied == [.lightGlass])
        #expect(defaults.string(forKey: "com.mycoder.theme") == "Sci-Fi Light")

        clock.desiredTheme = .dark
        clock.fire()
        let wait2 = await readiness.next()
        try #require(wait2 == 2)
        #expect(clock.applied == [.lightGlass, .dark])

        // A minute that doesn't cross a boundary must not reset global caches.
        clock.fire()
        let wait3 = await readiness.next()
        try #require(wait3 == 3)
        #expect(clock.applied == [.lightGlass, .dark])

        let timer = try #require(controller.timer)
        defer { timer.cancel() }
        controller.selectTheme(.paper)
        try #require(timer.isCancelled)
        #expect(controller.timer == nil)
        #expect(controller.mode == .manual)
        #expect(defaults.string(forKey: "com.mycoder.themeMode") == "manual")
        #expect(defaults.string(forKey: "com.mycoder.theme") == "Paper")

        // Release a tick already captured before the switch. It must not undo manual.
        clock.desiredTheme = .lightGlass
        clock.finish()
        await timer.value
        #expect(clock.waits == 3)
        #expect(controller.theme == .paper)
        #expect(clock.applied == [.lightGlass, .dark, .paper])
    }

    @Test("Both window publishers and settings controls share one unchanged legacy preference domain")
    func secondarySettingsUseSameThemeOwner() throws {
        let primaryDefaults = TestDefaults("window-theme-primary")
        primaryDefaults.set("Graphite", forKey: "com.mycoder.theme")
        primaryDefaults.set("manual", forKey: "com.mycoder.themeMode")
        let secondaryDefaults = TestDefaults("window-theme-secondary")
        secondaryDefaults.set("Dark", forKey: "com.mycoder.theme")
        secondaryDefaults.set("automatic", forKey: "com.mycoder.themeMode")
        var applications: [AppTheme] = []
        let controller = AppThemeController(
            defaults: primaryDefaults, applyPalette: { applications.append($0) }
        )
        controller.start()
        let bridge = DatabaseBridge(db: .createInMemory())
        let primary = AppState(defaults: primaryDefaults, databaseBridge: bridge, themeController: controller)
        let secondary = AppState(defaults: secondaryDefaults, databaseBridge: bridge,
                                 windowPersistence: .scene(UUID()), themeController: primary.themeController)
        #expect(primary.themeController === secondary.themeController)
        #expect(primary.appTheme == .graphite)
        #expect(secondary.appTheme == .graphite)
        #expect(secondary.appThemeMode == .manual)
        #expect(applications == [.graphite])

        var primaryUpdates = 0
        var secondaryUpdates = 0
        let one = primary.objectWillChange.sink { _ in primaryUpdates += 1 }
        let two = secondary.objectWillChange.sink { _ in secondaryUpdates += 1 }
        defer { one.cancel(); two.cancel() }

        secondary.selectAppTheme(.paper)
        #expect(primary.appTheme == .paper)
        #expect(secondary.appTheme == .paper)
        #expect(primaryUpdates == 1)
        #expect(secondaryUpdates == 1)
        #expect(applications == [.graphite, .paper])
        #expect(primaryDefaults.string(forKey: "com.mycoder.theme") == "Paper")
        #expect(secondaryDefaults.string(forKey: "com.mycoder.theme") == "Dark")
        #expect(secondaryDefaults.string(forKey: "com.mycoder.themeMode") == "automatic")
    }
}
