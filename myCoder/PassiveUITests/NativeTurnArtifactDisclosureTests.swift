import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderUI

@MainActor
private final class ReportedFilesNativeRecorder: NSObject {
    var nativePresses = 0
    var headerID: UUID?
    var headerAction: PrimitiveButtonStyleConfiguration?
    var count = 0
    var expanded = false
    var mounted: [UUID: TurnArtifactsMountComponent] = [:]

    @objc func nativePressed(_ sender: NSButton) { nativePresses += 1 }

    var fixture: TurnArtifactsMountFixture {
        TurnArtifactsMountFixture(header: { [weak self] id, configuration, count, expanded in
            guard let self else { return }
            if let configuration {
                headerID = id
                headerAction = configuration
                self.count = count
                self.expanded = expanded
            } else if headerID == id {
                headerID = nil
                headerAction = nil
            }
        }, presence: { [weak self] id, component, isMounted in
            if isMounted { self?.mounted[id] = component }
            else { self?.mounted.removeValue(forKey: id) }
        })
    }

    func matches(_ expected: Set<TurnArtifactsMountComponent>, expanded: Bool) -> Bool {
        headerAction != nil && count == 2 && self.expanded == expanded
            && mounted.count == expected.count && Set(mounted.values) == expected
    }
}

/// Emit independently flushed milestones: SwiftPM may return without
/// a final test event after an AppKit process exits abruptly.
private func artifactNativeMilestone(_ value: String) {
    FileHandle.standardError.write(Data(("MYCODER_ARTIFACT_NATIVE " + value + "\n").utf8))
}

/// Offscreen mount of the actual production compact disclosure button and
/// file rows. It captures the real Button configuration and triggers that
/// action, not a test-only expansion toggler or claimed system AX press.
/// The real AppKit NSButton target/action is the independent host witness.
@MainActor
@Suite("Mounted reported-file spoiler", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_ARTIFACT_DISCLOSURE"] == "1"
           && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeTurnArtifactDisclosureTests {
    private static let notice = "File availability does not verify edits, a commit or publication."
    private static let unavailable = "File unavailable"

    @Test("Actual disclosure Button reveals both reports and retires their mounted controls again")
    func togglesActualDisclosure() async throws {
        artifactNativeMilestone("test-enter")
        let fixture = try Fixture.create()
        defer {
            fixture.close()
            artifactNativeMilestone("fixture-closed")
        }
        artifactNativeMilestone("fixture-created")
        try await pressNativePositiveControl(fixture)
        try await wait(fixture, "Collapsed header/count or nonresident rows not established") {
            fixture.recorder.matches([], expanded: false)
        }
        try pressDisclosure(fixture)
        try await wait(fixture, "The production disclosure did not mount two reports and the existing file's actions") {
            fixture.recorder.matches(expandedWithExistingFile(), expanded: true)
        }
        try pressDisclosure(fixture)
        try await wait(fixture, "Collapsed disclosure still has mounted file controls") {
            fixture.recorder.matches([], expanded: false)
        }
        #expect(fixture.recorder.nativePresses == 1)
        #expect(!fixture.mount.window.isKeyWindow && !fixture.mount.window.isMainWindow)
    }

    @Test("Real expanded rows retire actual mounted actions after the synthetic file disappears")
    func refreshesExpandedAvailability() async throws {
        artifactNativeMilestone("test-enter")
        let fixture = try Fixture.create()
        defer {
            fixture.close()
            artifactNativeMilestone("fixture-closed")
        }
        artifactNativeMilestone("fixture-created")
        try await pressNativePositiveControl(fixture)
        try await wait(fixture, "Initial collapsed header was not mounted") {
            fixture.recorder.matches([], expanded: false)
        }
        try pressDisclosure(fixture)
        try await wait(fixture, "Initial existing and missing rows had no distinct mounted controls") {
            fixture.recorder.matches(expandedWithExistingFile(), expanded: true)
        }
        try FileManager.default.removeItem(at: fixture.present)
        try #require(!FileManager.default.fileExists(atPath: fixture.present.path))
        try await wait(fixture, "The actual periodic view did not retire the removed file's mounted actions",
                       timeout: .seconds(7)) {
            fixture.recorder.matches(expandedWithMissingFiles(), expanded: true)
        }
        try pressDisclosure(fixture)
        try await wait(fixture, "Rows remain mounted after closing the refreshed spoiler") {
            fixture.recorder.matches([], expanded: false)
        }
    }

    private func expandedWithExistingFile() -> Set<TurnArtifactsMountComponent> {
        [.notice(Self.notice), .row("out.html"), .row("gone.html"),
         .unavailable(path: "gone.html", title: Self.unavailable),
         .action(path: "out.html", title: "Show in Finder"),
         .action(path: "out.html", title: "Save as…"),
         .action(path: "out.html", title: "Open in browser"),
         .action(path: "out.html", title: "Open")]
    }

    private func expandedWithMissingFiles() -> Set<TurnArtifactsMountComponent> {
        [.notice(Self.notice), .row("out.html"), .row("gone.html"),
         .unavailable(path: "out.html", title: Self.unavailable),
         .unavailable(path: "gone.html", title: Self.unavailable)]
    }

    private func pressNativePositiveControl(_ fixture: Fixture) async throws {
        let native = fixture.mount.positive
        try #require(native.window === fixture.mount.window && native.isEnabled)
        try #require(native.bounds.width > 1 && native.bounds.height > 1)
        try #require(fixture.mount.host.window === fixture.mount.window)
        // Actual AppKit target/action without AX, foreground or global input.
        // NSControl dispatches its actual configured selector. Avoid
        // performClick's AppKit event/animation path in a non-key window.
        artifactNativeMilestone("native-selector-enter")
        let selector = try #require(native.action)
        try #require(native.sendAction(selector, to: native.target))
        artifactNativeMilestone("native-selector-return")
        try await wait(fixture, "Native NSButton target/action did not execute") {
            fixture.recorder.nativePresses == 1
        }
        artifactNativeMilestone("native-positive-confirmed")
    }

    private func pressDisclosure(_ fixture: Fixture) throws {
        let action = try #require(fixture.recorder.headerAction)
        artifactNativeMilestone("real-disclosure-trigger-enter")
        action.trigger()
        artifactNativeMilestone("real-disclosure-trigger-return")
    }

    private func wait(_ fixture: Fixture, _ failure: String, timeout: Duration = .seconds(4),
                      until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        repeat {
            fixture.mount.layout()
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        try #require(predicate(), Comment(rawValue: failure))
    }

    @MainActor
    private final class Fixture {
        let root: URL
        let present: URL
        let mount: Mount
        let recorder: ReportedFilesNativeRecorder

        private init(root: URL, present: URL, mount: Mount, recorder: ReportedFilesNativeRecorder) {
            self.root = root
            self.present = present
            self.mount = mount
            self.recorder = recorder
        }

        private static func privateScratch() throws -> URL {
            let env = ProcessInfo.processInfo.environment
            try #require(TestRunDetector.isRunningTests && env["MIMO_TEST_MODE"] == "1")
            let scratch = WebToolProtocolEmulator.resolvedPath(try #require(env["MYCODER_TEST_TMP"]))
            try #require(scratch.hasPrefix("/private/tmp/") || scratch.hasPrefix("/private/var/folders/"))
            let log = try #require(AppLog.scopedTestLogDestination)
            let logRoot = log.deletingLastPathComponent().deletingLastPathComponent().path
            try #require(WebToolProtocolEmulator.resolvedPath(logRoot) == scratch)
            let attributes = try FileManager.default.attributesOfItem(atPath: scratch)
            let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
            try #require(permissions.intValue & 0o077 == 0)
            return URL(fileURLWithPath: scratch, isDirectory: true)
        }

        static func create() throws -> Fixture {
            let scratch = try privateScratch()
            artifactNativeMilestone("private-scratch-confirmed")
            // Seed process-local appearance before any fallback read. Direct
            // write-file reports do not invoke the deferred shell HOME.
            Color.mimo.setTheme(.dark)
            LocalizationRuntime.currentLanguage = .english
            let root = scratch.appendingPathComponent("artifact-disclosure-" + UUID().uuidString, isDirectory: true)
            let present = root.appendingPathComponent("out.html")
            let fm = FileManager.default
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            do {
                try "<html>synthetic reported output</html>".write(to: present, atomically: true, encoding: .utf8)
                let parts: [MessagePartContent] = [
                    .toolCall(name: "write_file", args: #"{"path":"out.html"}"#, result: "ok", callID: "1"),
                    .toolCall(name: "write_file", args: #"{"path":"gone.html"}"#, result: "ok", callID: "2"),
                ]
                try #require(!fm.fileExists(atPath: root.appendingPathComponent("gone.html").path))
                let recorder = ReportedFilesNativeRecorder()
                artifactNativeMilestone("owned-file-created")
                let mount = try Mount(VStack(alignment: .leading, spacing: 10) {
                    TurnArtifactsBlock(parts: parts, projectRoot: root.path, fixture: recorder.fixture)
                    Spacer(minLength: 0)
                }.padding(16).environment(\.interfaceFontScale, 1), recorder: recorder)
                return Fixture(root: root, present: present, mount: mount, recorder: recorder)
            } catch {
                remove(root)
                throw error
            }
        }

        func close() {
            mount.close()
            Self.remove(root)
        }

        private static func remove(_ root: URL) {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Could not remove the private artifact fixture: \(error)") }
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow
        let positive: NSButton

        init<V: View>(_ view: V, recorder: ReportedFilesNativeRecorder) throws {
            artifactNativeMilestone("appkit-shared-enter")
            _ = NSApplication.shared
            artifactNativeMilestone("appkit-shared-return")
            let screens = NSScreen.screens
            try #require(!screens.isEmpty)
            let frame = NSRect(x: -20_000, y: -20_000, width: 560, height: 520)
            try #require(screens.allSatisfy { !$0.frame.intersects(frame) })
            let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
            artifactNativeMilestone("host-enter")
            host = NSHostingView(rootView: view)
            artifactNativeMilestone("host-return")
            host.frame = NSRect(x: 0, y: 0, width: frame.width, height: frame.height - 40)
            artifactNativeMilestone("native-button-enter")
            positive = NSButton(title: "QA native positive control", target: recorder,
                                action: #selector(ReportedFilesNativeRecorder.nativePressed(_:)))
            artifactNativeMilestone("native-button-return")
            positive.frame = NSRect(x: 16, y: frame.height - 36, width: 240, height: 24)
            container.addSubview(host)
            container.addSubview(positive)
            artifactNativeMilestone("window-enter")
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            artifactNativeMilestone("window-return")
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            artifactNativeMilestone("attach-enter")
            window.contentView = container
            window.setFrameOrigin(frame.origin)
            artifactNativeMilestone("attach-return")
            do {
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
                artifactNativeMilestone("order-back-enter")
                window.orderBack(nil)
                artifactNativeMilestone("order-back-return")
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) }
                    && !window.isKeyWindow && !window.isMainWindow)
                artifactNativeMilestone("offscreen-confirmed")
            } catch {
                close()
                throw error
            }
        }

        func layout() {
            window.contentView?.layoutSubtreeIfNeeded()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
