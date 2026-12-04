import Foundation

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
}
