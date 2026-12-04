import Foundation

/// Opt-in gate for the manual/system test target.
///
/// `myCoderManualTests` contains tests that touch real system resources:
/// the live `NSPasteboard.general`, real `python3`/`sourcekit-lsp` processes,
/// running servers, or a running myCoder.app. They must never run during the
/// normal automatic suite; `scripts/run-manual-tests.sh` sets
/// `MYCODER_MANUAL_TESTS=1` explicitly.
enum ManualTestGate {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["MYCODER_MANUAL_TESTS"] == "1"
    }
}
