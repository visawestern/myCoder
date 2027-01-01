import AppKit
import Darwin
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@MainActor @Observable
fileprivate final class NativeTerminalMountedOwner {
    var collapsed: Set<RightPanelSection> = []
    var positivePresses = 0
    private let visit = UUID()
    let sessionID: String
    init(sessionID: String) { self.sessionID = sessionID }
    var scope: TerminalActivityScope {
        TerminalActivityScope(owner: ObjectIdentifier(self), sessionID: sessionID,
                              sessionDirectory: "/synthetic", selectionEpoch: 1, workspaceVisit: visit)
    }
    func toggle(_ section: RightPanelSection) {
        if collapsed.contains(section) { collapsed.remove(section) }
        else { collapsed.insert(section) }
    }
}


/// Actual terminal controls mounted in a non-key, offscreen window.
/// No AppState, provider, user preferences or pasteboard is used.
@MainActor
@Suite("Actual mounted terminal controls", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_TERMINAL_NATIVE"] == "1"))
struct NativeTerminalPanelDisclosureTests {
    private let header = "rightPanelSpoiler.terminal"
    private let empty = "terminal.empty"
    private let positive = "terminal.qa.positive"
    private let a = "terminal-native-a"
    private let b = "terminal-native-b"

    @MainActor
    private final class Receipts {
        final class Entry {
            weak var marker: NSView?
            let configuration: PrimitiveButtonStyleConfiguration?
            let text: String?
            init(marker: NSView, configuration: PrimitiveButtonStyleConfiguration?, text: String?) {
                self.marker = marker; self.configuration = configuration; self.text = text
            }
        }
        private var entries: [String: Entry] = [:]
        var port: MountedControlReceiptPort {
            MountedControlReceiptPort { [weak self] id, marker, configuration, text in
                self?.entries[id] = Entry(marker: marker, configuration: configuration, text: text)
            }
        }
        func mounted(_ id: String, in window: NSWindow) -> Entry? {
            guard let entry = entries[id], let marker = entry.marker, marker.window === window,
                  let host = window.contentView, marker.isDescendant(of: host), !marker.isHiddenOrHasHiddenAncestor,
                  marker.bounds.width.isFinite, marker.bounds.height.isFinite,
                  marker.bounds.width > 1, marker.bounds.height > 1 else { return nil }
            return entry
        }
    }

    @MainActor
    private final class NativeWitness: NSObject {
        weak var button: NSButton?
        var presses = 0
        @objc func pressed(_ sender: NSButton) { presses += 1 }
    }

    @MainActor
    private struct NativePositive: NSViewRepresentable {
        let witness: NativeWitness
        func makeNSView(context: Context) -> NSButton {
            let button = NSButton(title: "Native QA positive", target: witness, action: #selector(NativeWitness.pressed(_:)))
            witness.button = button
            return button
        }
        func updateNSView(_ nsView: NSButton, context: Context) { witness.button = nsView }
    }

    @MainActor
    private struct Mounted: View {
        let owner: NativeTerminalMountedOwner
        let center: BackgroundCommandCenter
        let receipts: Receipts
        let witness: NativeWitness
        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                NativePositive(witness: witness).frame(width: 180, height: 26)
                Button("QA terminal positive control") { owner.positivePresses += 1 }
                    .mountedControlButtonStyle("terminal.qa.positive", port: receipts.port)
                TerminalSectionContent(
                    spoiler: RightPanelSpoilerBinding(collapsed: owner.collapsed, onToggle: owner.toggle),
                    notifications: .default, renderedScope: owner.scope, liveScope: { owner.scope },
                    readSnapshot: { await center.activeSnapshot(sessionID: $0) }, openTerminal: {},
                    stopTask: { await center.cancel(id: $0) },
                    removeTask: { _ = await center.remove(id: $0) },
                    controlReceipt: receipts.port
                )
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.interfaceFontScale, 1)
            .environment(\.colorScheme, .dark)
        }
    }

    private final class OffscreenWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    @MainActor
    private struct Fixture {
        let owner: NativeTerminalMountedOwner
        let center: BackgroundCommandCenter
        let window: NSWindow
        let host: NSView
        let receipts: Receipts
        let witness: NativeWitness

        static func create(sessionID: String) throws -> Fixture {
            Color.mimo.setTheme(.dark)
            try #require(Color.mimo.appThemeNow == .dark)
            _ = NSApplication.shared
            let owner = NativeTerminalMountedOwner(sessionID: sessionID), center = BackgroundCommandCenter()
            let receipts = Receipts(), witness = NativeWitness()
            let host = NSHostingView(rootView: Mounted(owner: owner, center: center, receipts: receipts, witness: witness))
            let frame = NSRect(x: -22000, y: -22000, width: 460, height: 500)
            let window = OffscreenWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.alphaValue = 0
            window.contentView = host
            window.setFrame(frame, display: false)
            window.orderBack(nil)
            guard !window.isKeyWindow && !window.isMainWindow && window.alphaValue == 0
                    && NSScreen.screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else {
                window.orderOut(nil); window.contentView = nil; window.close()
                throw FixtureFailure.unsafeWindow
            }
            return Fixture(owner: owner, center: center, window: window, host: host,
                           receipts: receipts, witness: witness)
        }

        func close() { window.orderOut(nil); window.contentView = nil; window.close() }
        func layout() { host.layoutSubtreeIfNeeded(); window.displayIfNeeded() }
    }

    private enum FixtureFailure: Error { case unsafeWindow }

    @Test("Actual controls disclose before, during and after execution, then stop only their own task")
    func realControlsBeforeDuringAfter() async throws {
        let cwd = try requirePrivateShellRoot()
        let f = try Fixture.create(sessionID: a)
        defer { f.close() }
        try await wait(f, "Native AppKit positive button did not mount") { f.witness.button?.window === f.window }
        let nativeButton = try #require(f.witness.button)
        try #require(nativeButton.window === f.window && nativeButton.isEnabled)
        let nativeAction = try #require(nativeButton.action)
        try #require(NSApplication.shared.sendAction(nativeAction, to: nativeButton.target, from: nativeButton))
        try await wait(f, "Native AppKit target/action did not run") { f.witness.presses == 1 }
        try await press(positive, in: f)
        try await wait(f, "Actual primitive positive configuration did not run") { f.owner.positivePresses == 1 }
        try await wait(f, "Empty header/body absent before first task") { has(header, in: f) && has(empty, in: f) }
        try await press(header, in: f)
        try await wait(f, "Actual header did not collapse before first task") {
            f.owner.collapsed.contains(.terminal) && !has(empty, in: f)
        }

        var started: [String] = []
        do {
            let first = await f.center.start(command: #"printf '%s\n' 'MYCODER_TERMINAL_OWNER_A'; exec /bin/sleep 20"#,
                workingDirectory: cwd, sessionID: a, timeoutSeconds: 25)
            started.append(first)
            let second = await f.center.start(command: #"printf '%s\n' 'MYCODER_TERMINAL_OWNER_B'; exec /bin/sleep 20"#,
                workingDirectory: cwd, sessionID: b, timeoutSeconds: 25)
            started.append(second)
            try await requireLiveMarker(f.center, id: first, marker: "MYCODER_TERMINAL_OWNER_A")
            try await requireLiveMarker(f.center, id: second, marker: "MYCODER_TERMINAL_OWNER_B")
            try #require(await f.center.activeSnapshot(sessionID: a).map(\.id) == [first])
            try #require(await f.center.activeSnapshot(sessionID: b).map(\.id) == [second])
            let title = "terminal.task.\(first).title", foreign = "terminal.task.\(second).title"
            let output = "terminal.task.\(first).output", stop = "terminal.task.\(first).stop"
            #expect(!has(title, in: f) && !has(foreign, in: f))
            try await press(header, in: f)
            try await wait(f, "Running row absent or foreign row leaked") {
                !f.owner.collapsed.contains(.terminal) && has(title, in: f) && has(stop, in: f)
                    && !has(foreign, in: f) && !has(empty, in: f)
            }
            try await press(title, in: f)
            try await wait(f, "Actual row did not expose live output") {
                values(output, in: f).contains(where: { $0.contains("MYCODER_TERMINAL_OWNER_A") })
            }
            try await press(header, in: f)
            try await wait(f, "Running controls remain exposed while collapsed") {
                f.owner.collapsed.contains(.terminal) && !has(title, in: f) && !has(stop, in: f)
            }
            try await press(header, in: f)
            try await wait(f, "Running controls did not return") {
                has(title, in: f) && has(stop, in: f) && !has(foreign, in: f)
            }
            try await press(stop, in: f)
            let retired = try #require(await f.center.awaitCompletion(id: first, timeoutSeconds: 5))
            #expect(retired.state == .terminated && retired.outputSettled)
            #expect(retired.output.contains("MYCODER_TERMINAL_OWNER_A")
                    && !retired.output.contains("MYCODER_TERMINAL_OWNER_B"))
            try #require(await f.center.activeSnapshot(sessionID: b).map(\.id) == [second])
            try await wait(f, "Stopped row did not retire, or empty header disappeared") {
                has(header, in: f) && has(empty, in: f) && !has(title, in: f)
                    && !has(stop, in: f) && !has(foreign, in: f)
            }
            try await press(header, in: f)
            try await wait(f, "Header no longer toggles after stop") {
                f.owner.collapsed.contains(.terminal) && !has(empty, in: f)
            }
            try await press(header, in: f)
            try await wait(f, "Empty section did not reopen") {
                !f.owner.collapsed.contains(.terminal) && has(empty, in: f)
            }
        } catch {
            await cleanup(f.center, ids: started)
            throw error
        }
        await cleanup(f.center, ids: started)
        #expect(await f.center.activeTasks().isEmpty)
        #expect(!f.window.isKeyWindow && !f.window.isMainWindow && f.window.alphaValue == 0)
    }

    private func wait(_ f: Fixture, _ message: String, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            f.layout()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        try #require(condition(), Comment(rawValue: message))
    }

    private func has(_ id: String, in f: Fixture) -> Bool {
        f.receipts.mounted(id, in: f.window) != nil
    }

    private func values(_ id: String, in f: Fixture) -> [String] {
        guard let text = f.receipts.mounted(id, in: f.window)?.text else { return [] }
        return [text]
    }

    private func press(_ id: String, in f: Fixture) async throws {
        try await wait(f, "Mounted actual Button configuration missing: \(id)") {
            f.receipts.mounted(id, in: f.window)?.configuration != nil
        }
        let configuration = try #require(f.receipts.mounted(id, in: f.window)?.configuration)
        // This is the real production Button's configuration, not an
        // alternate callback. No OS AX or physical mouse click is asserted.
        configuration.trigger()
    }

    private func requireLiveMarker(_ center: BackgroundCommandCenter, id: String, marker: String) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            let task = try #require(await center.task(id: id))
            try #require(task.state == .running)
            if task.liveOutput.contains(marker) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        let task = try #require(await center.task(id: id))
        try #require(task.state == .running && task.liveOutput.contains(marker))
    }

    private func cleanup(_ center: BackgroundCommandCenter, ids: [String]) async {
        for id in ids { await center.cancel(id: id) }
        for id in ids { _ = await center.awaitCompletion(id: id, timeoutSeconds: 5) }
    }

    /// Proven process fixture guard, with additional scoped AppLog requirement.
    private func requirePrivateShellRoot() throws -> String {
        let env = ProcessInfo.processInfo.environment
        try #require(TestRunDetector.isRunningTests && env["MIMO_TEST_MODE"] == "1")
        try #require(env["MYCODER_SCOPED_TEST_TARGET"] == "MyCoderPassiveUITests")
        try #require(env["MYCODER_LIVE_TESTS"] == "0" && env["MIMO_LIVE_TESTS"] == "0")
        try #require(env["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        let arguments = CommandLine.arguments
        let filters = arguments.enumerated().compactMap { index, argument -> String? in
            if argument == "--filter", index + 1 < arguments.count { return arguments[index + 1] }
            if argument.hasPrefix("--filter=") { return String(argument.dropFirst("--filter=".count)) }
            return nil
        }
        try #require(filters == ["NativeTerminalPanelDisclosureTests/realControlsBeforeDuringAfter"])
        let home = try privateDirectory(env["HOME"]), work = try privateDirectory(env["MYCODER_TEST_TMP"])
        let root = try privateDirectory(parent(of: work))
        try #require(parent(of: root) == "/private/tmp" && parent(of: home) == root && home != work)
        let shellHome = try privateDirectory(env["ZDOTDIR"]), shellTemp = try privateDirectory(env["TMPDIR"])
        try #require(shellHome == home && shellTemp == work)
        if let declared = env["CFFIXED_USER_HOME"] { try #require(try privateDirectory(declared) == home) }
        try #require(missing("/etc/zshenv") && missing(home + "/.zshenv"))
        let log = try #require(AppLog.scopedTestLogDestination)
        let logPath = log.path.hasPrefix("/tmp/") ? "/private" + log.path : log.path
        try #require(logPath.hasPrefix(work + "/"))
        return work
    }

    private func parent(of path: String) -> String? {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return nil }
        return String(path[..<slash])
    }
    private func privateDirectory(_ raw: String?) throws -> String {
        let path = try #require(raw)
        let lexical = path.hasSuffix("/") ? String(path.dropLast()) : path
        let declared = lexical.hasPrefix("/tmp/") ? "/private" + lexical : lexical
        try #require(declared.hasPrefix("/private/tmp/"))
        let pointer = try #require(path.withCString { realpath($0, nil) })
        defer { free(pointer) }
        try #require(String(cString: pointer) == declared)
        var info = stat()
        try #require(declared.withCString { lstat($0, &info) } == 0)
        try #require((info.st_mode & S_IFMT) == S_IFDIR && (info.st_mode & 0o777) == 0o700)
        try #require(info.st_uid == geteuid() && getuid() == geteuid() && geteuid() != 0)
        return declared
    }
    private func missing(_ path: String) -> Bool {
        var info = stat()
        return path.withCString { lstat($0, &info) } != 0 && errno == ENOENT
    }
}
