import Foundation
@testable import myCoder

/// Cross-suite mutual exclusion for the process-global DI seams of
/// `AppAccessibilityBridge`.
///
/// Swift Testing runs suites in parallel, while `isTrusted`,
/// `keyWindowProvider` and `attributeReader` are static vars. Two suites that
/// swap them at the same time observe each other's fakes: the full-suite run
/// failed nondeterministically in `AppAccessibilityBridgeTests` because a
/// parallel suite had installed a fake window / trust value. Every test that
/// reads or mutates those seams holds this lock for its whole body.
enum AppAccessibilityBridgeTestLock {
    private static let mutex = NSLock()

    static func lock() {
        mutex.lock()
    }

    static func unlock() {
        mutex.unlock()
    }

    /// - Input: нет.
    /// - Output: функция, которая возвращает прежние швы и снимает лок;
    ///   её вызывают в `defer` того же потока (у `@MainActor`-теста — главного).
    /// - What: берёт лок и фиксирует `isTrusted = true`,
    ///   `keyWindowProvider = nil` — «доверенный раннер без окна». Без этого
    ///   ответ роутера зависит от того, выдал ли macOS раннеру Accessibility.
    /// - Dependencies: `AppAccessibilityBridge` (статические швы).
    static func pinTrustedWithoutWindow() -> () -> Void {
        lock()
        let oldTrusted = AppAccessibilityBridge.isTrusted
        let oldWindow = AppAccessibilityBridge.keyWindowProvider
        AppAccessibilityBridge.isTrusted = { true }
        AppAccessibilityBridge.keyWindowProvider = { nil }
        return {
            AppAccessibilityBridge.isTrusted = oldTrusted
            AppAccessibilityBridge.keyWindowProvider = oldWindow
            unlock()
        }
    }
}
