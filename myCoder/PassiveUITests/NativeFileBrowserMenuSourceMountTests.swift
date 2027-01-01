import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@MainActor @Observable
fileprivate final class NativeFileMenuSourceFixtureState {
    var rowChat = "synthetic-a"
    var visible = true
}

/// The same real Equatable renderer boundary as the production feed.
@MainActor
fileprivate struct NativeFileMenuSourceEquatableRow: View, Equatable {
    private static let appearance = PassiveRenderAppearance(theme: .paper, language: .english)
    let root: String
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.root == rhs.root }

    var body: some View {
        SelectableMarkdownTextView(text: "Synthetic file report.", fontSize: 14,
            textColor: Self.appearance.color(\.textPrimary), projectRoot: root,
            isLightInterface: true, appearance: Self.appearance)
            .frame(width: 320)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Actual passive SwiftUI rendering/update/dismantle and the native
/// menu source validator. The owner capture at the scene boundary is
/// injected because this fixture is deliberately non-key/offscreen.
@MainActor
@Suite("Mounted native file-menu source lifecycle", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
           && ProcessInfo.processInfo.environment["MYCODER_NATIVE_FILE_MENU_OWNER"] == "1"))
struct NativeFileBrowserMenuSourceMountTests {
    @MainActor
    private final class Recorder {
        private let bridge = NSObject()
        var opened: [URL] = []

        var capture: BrowserFileMenuCapture {
            BrowserFileMenuCapture { [weak self] _, row, root, source in
                guard let self else { return nil }
                let owner = BrowserFileMenuOwner(sceneID: row.display.windowID, attachmentID: UUID(),
                    localVisitID: nil, backendVisit: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1),
                    feedVisitID: UUID(), bridgeIdentity: ObjectIdentifier(bridge), databaseVisitID: UUID(),
                    scope: .init(projectID: "synthetic", projectPath: root,
                                 chatID: row.display.chatID, chatDirectory: root), root: root)
                return BrowserFileMenuAction(owner: owner, currentOwner: { owner },
                                             sourceIsCurrent: source.isCurrent, open: { [weak self] url in
                    self?.opened.append(url)
                })
            }
        }
    }

    @MainActor
    private struct Probe: View {
        let state: NativeFileMenuSourceFixtureState
        let recorder: Recorder
        let root: String

        var body: some View {
            Group {
                if state.visible {
                    NativeFileMenuSourceEquatableRow(root: root).equatable()
                        .modifier(PassiveTextPoolRowScope(chatID: state.rowChat, messageID: "fixture-row"))
                } else { Color.clear }
            }
            .frame(width: 360, height: 180)
            .modifier(PassiveChatDisplayScope(chatID: "synthetic-a", projectRoot: root))
            .environment(\.browserFileMenuCapture, recorder.capture)
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .environment(\.colorScheme, .light)
        }
    }

    @Test("Genuine update and dismantle revoke old menus when the same native row returns or enters the pool")
    func sameNativeRowAndRecycledLeafRetireActions() async throws {
        let root = try scratch()
        defer { remove(root) }
        let file = root.appendingPathComponent("native source #report.html")
        try "<html>embedded fixture</html>".write(to: file, atomically: true, encoding: .utf8)
        let state = NativeFileMenuSourceFixtureState(), recorder = Recorder()
        let mount = try Mount(Probe(state: state, recorder: recorder, root: root.path)
            .modifier(WorkspaceSidebarSceneScope()))
        defer { mount.close() }
        try await wait(mount, "The actual selectable leaf did not bind the native source") {
            leaf(in: mount.host)?.renderPoolRowReceipt != nil
                && leaf(in: mount.host)?.browserFileMenuOrigin != nil
        }
        let native = try #require(leaf(in: mount.host))
        let originalRow = try #require(native.renderPoolRowReceipt)
        let firstEpoch = native.browserFileMenuEpoch.id
        // Hold the real menu coordinator across genuine dismantle so selector
        // invocation cannot pass the test merely by losing its weak target.
        let coordinator = try #require(native.menuCoordinator)
        coordinator.applicationCandidates = { _ in (default: nil, others: []) }
        let oldItem = try capturedItem(native, coordinator: coordinator, window: mount.window, file: file)
        let positive = try capturedItem(native, coordinator: coordinator, window: mount.window, file: file)
        try dispatch(positive, coordinator: coordinator)
        #expect(recorder.opened == [file])
        #expect(native.browserFileMenuEpoch.id == firstEpoch)

        // The displayed feed itself did not change. The row's receipt becomes
        // unavailable and is later restored byte-for-byte on the same view.
        state.rowChat = "synthetic-foreign"
        try await wait(mount, "The real native leaf retained the old unavailable source") {
            leaf(in: mount.host) === native && native.renderPoolRowReceipt == nil
                && native.browserFileMenuOrigin == nil && native.browserFileMenuEpoch.id != firstEpoch
        }
        let missingEpoch = native.browserFileMenuEpoch.id
        state.rowChat = "synthetic-a"
        try await wait(mount, "The same native view did not rebind its original row with a new epoch") {
            leaf(in: mount.host) === native && native.renderPoolRowReceipt == originalRow
                && native.browserFileMenuOrigin != nil && native.browserFileMenuEpoch.id != missingEpoch
        }
        let reboundEpoch = native.browserFileMenuEpoch.id
        #expect(reboundEpoch != firstEpoch)
        try dispatch(oldItem, coordinator: coordinator)
        #expect(recorder.opened == [file])
        let freshPositive = try capturedItem(native, coordinator: coordinator, window: mount.window, file: file)
        try dispatch(freshPositive, coordinator: coordinator)
        #expect(recorder.opened == [file, file])

        let staleAfterDetach = try capturedItem(native, coordinator: coordinator, window: mount.window, file: file)
        let pool = RenderedTextViewPool()
        let renderKey = try #require(native.renderPoolKey)
        native.renderPool = pool
        state.visible = false
        try await wait(mount, "The actual SwiftUI dismantle failed to retire the source/pool the native leaf") {
            pool.occupancy(receipt: originalRow) == 1 && native.window == nil && native.superview == nil
                && native.browserFileMenuOrigin == nil && native.browserFileMenuEpoch.id != reboundEpoch
        }
        let recycled = try #require(pool.dequeue(key: renderKey, owner: originalRow.display.windowID))
        #expect(recycled === native)
        #expect(recycled.browserFileMenuOrigin == nil)
        #expect(recycled.browserFileMenuEpoch.id != firstEpoch
            && recycled.browserFileMenuEpoch.id != reboundEpoch)
        try dispatch(staleAfterDetach, coordinator: coordinator)
        #expect(recorder.opened == [file, file])
        #expect(pool.occupancy(receipt: originalRow) == 0)
        #expect(!mount.window.isKeyWindow && !mount.window.isMainWindow)
    }

    private func scratch() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        try #require(TestRunDetector.isRunningTests && env["MIMO_TEST_MODE"] == "1")
        let scratch = WebToolProtocolEmulator.resolvedPath(try #require(env["MYCODER_TEST_TMP"]))
        try #require(scratch.hasPrefix("/private/tmp/") || scratch.hasPrefix("/private/var/folders/"))
        let log = try #require(AppLog.scopedTestLogDestination)
        let logRoot = log.deletingLastPathComponent().deletingLastPathComponent().path
        try #require(WebToolProtocolEmulator.resolvedPath(logRoot) == scratch)
        let root = URL(fileURLWithPath: scratch, isDirectory: true)
            .appendingPathComponent("native-file-menu-source-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        return root
    }

    private func remove(_ root: URL) {
        do { try FileManager.default.removeItem(at: root) }
        catch { Issue.record("Could not remove the private native file-menu fixture: \(error)") }
    }

    private func capturedItem(_ native: PathClickTextView, coordinator: FileOpenMenuCoordinator,
                              window: NSWindow, file: URL) throws -> NSMenuItem {
        // Refuse a replaced coordinator before any production menu call:
        // only this injected presenter may receive the native menu.
        try #require(native.menuCoordinator === coordinator && native.window === window)
        var captured: NSMenu?
        coordinator.menuPresenter = { menu, _ in captured = menu }
        defer { coordinator.menuPresenter = nil }
        // Real production native-source menu construction, not a test-only
        // toggle. The presenter prevents any physical popup.
        native.presentOwnedFileMenu(for: file.path, at: .zero, from: window)
        let item = try #require(captured?.items.first?.submenu?.items.first {
            $0.title == "Open in Internal Browser"
        })
        try #require(item.action != nil && item.target === coordinator)
        return item
    }

    private func dispatch(_ item: NSMenuItem, coordinator: FileOpenMenuCoordinator) throws {
        let selector = try #require(item.action)
        try #require(item.target === coordinator)
        try #require(NSApplication.shared.sendAction(selector, to: coordinator, from: item))
    }

    private func leaf(in view: NSView) -> PathClickTextView? {
        if let text = view as? PathClickTextView { return text }
        for child in view.subviews {
            if let text = leaf(in: child) { return text }
        }
        return nil
    }

    private func wait(_ mount: Mount, _ failure: String, until observed: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if observed() { return }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        try #require(observed(), Comment(rawValue: failure))
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    @MainActor
    private final class Mount {
        let window: NSWindow
        let host: NSView

        init<V: View>(_ root: V) throws {
            _ = NSApplication.shared
            let screens = NSScreen.screens
            try #require(!screens.isEmpty)
            let frame = NSRect(x: -19_000, y: -19_000, width: 360, height: 180)
            try #require(screens.allSatisfy { !$0.frame.intersects(frame) })
            host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            do {
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
                window.orderBack(nil)
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) }
                    && !window.isKeyWindow && !window.isMainWindow)
            } catch {
                close()
                throw error
            }
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
