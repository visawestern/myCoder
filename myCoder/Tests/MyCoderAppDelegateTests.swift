import Foundation
import Testing
import AppKit
@testable import myCoder

/// Ветви `MyCoderAppDelegate` через DI-швы (signal/window/shutdown заменяются
/// счётчиками) — без реальных signal handlers, остановки серверов и движка.
@MainActor
@Suite("AppDelegate — жизненный цикл (DI)", .serialized)
struct MyCoderAppDelegateTests {

    @Test("applicationDidFinishLaunching: вызывает signal и window fitting")
    func didFinishLaunching() {
        let delegate = MyCoderAppDelegate()
        var signals = 0, windows = 0
        delegate.installSignals = { _ in signals += 1 }
        delegate.startWindowFitting = { _ in windows += 1 }

        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        #expect(signals == 1)
        #expect(windows == 1)
    }

    @Test("applicationWillTerminate: shutdown вызывается один раз")
    func willTerminateOnce() {
        let delegate = MyCoderAppDelegate()
        var shutdowns = 0
        delegate.performShutdown = { shutdowns += 1 }

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(shutdowns == 1)
    }

    @Test("shutdown без DI-шва: реальные синглтоны не падают в headless")
    func shutdownRealSafely() {
        let delegate = MyCoderAppDelegate()
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        // Дошли сюда — реальные синглтоны не упали.
    }
}
