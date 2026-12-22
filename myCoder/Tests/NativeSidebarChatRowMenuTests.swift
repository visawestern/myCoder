import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// Queries the real menu at a window-local point, without posting a click,
/// activating the app, showing the menu or installing any global event monitor.
@MainActor
@Suite("Mounted sidebar chat menus", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_SIDEBAR_MENU"] == "1"))
struct NativeSidebarChatRowMenuTests {
    private enum Region: Hashable { case control, project, standalone, recorder }
    private enum Space: Hashable, Sendable { case rows }

    @MainActor
    private final class Layout {
        var frames: [Region: CGRect] = [:]
    }

    @MainActor
    private final class Recorder {
        var calls: [String] = []
        var isRenaming = false
        var renameText = ""
    }

    @Test("Real project and standalone rows expose the right menu across their width",
          arguments: [260, 420])
    func menusReachPaddingAndBlankSpace(width: Int) async throws {
        try requireNativeSidebarHost()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-sidebar-menu-\(UUID().uuidString)", isDirectory: true)
        let database = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: directory)
        try #require(database.db.isInMemory)
        let defaults = TestDefaults("mounted-sidebar-chat-menus")
        defer { defaults.removeDomain() }
        try #require(!AppState.serverConnectionEnabled(defaults: defaults))
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let state = AppState(defaults: defaults, databaseBridge: database)
        try #require(!state.serverConnected)
        let actualTemp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        try #require(state.registryHomeDirectory.deletingLastPathComponent().resolvingSymlinksInPath().path
                     == actualTemp.path)
        let project = ChatSession(id: "menu-project-fixture", title: "A", directory: directory.path)
        let standalone = ChatSession(id: "menu-standalone-fixture", title: "B", directory: "")
        let workspace = Workspace(name: "Menu fixture", path: directory.path, branch: "main")
        let node = SidebarProjectlessChatNode(id: standalone.id, title: standalone.title,
                                              session: standalone, children: [], isPinned: true)
        let layout = Layout()
        let controlTitle = "Only this fixture's menu"
        let view = VStack(spacing: 16) {
            measured(Text("Sanity check")
                .frame(width: CGFloat(width), height: 28)
                .contentShape(Rectangle())
                .contextMenu { Button(controlTitle) {} }, .control, layout)
            measured(SessionTaskRow(session: project, workspace: workspace,
                                    groupColor: .blue), .project, layout)
            measured(ProjectlessChatRow(node: node), .standalone, layout)
        }
        .frame(width: CGFloat(width), height: 180, alignment: .top)
        .coordinateSpace(name: Space.rows)
        .environmentObject(state)
        .environment(state.environment)
        .environment(state.uiServices)

        let mount = Mount(view, width: width)
        defer { mount.close() }
        try await waitForLayout(mount, layout, [.control, .project, .standalone])
        let control = try #require(layout.frames[.control])
        let projectFrame = try #require(layout.frames[.project])
        let standaloneFrame = try #require(layout.frames[.standalone])

        let resolvedControlMenu = try mount.menu(at: CGPoint(x: control.midX, y: control.midY))
        let controlMenu = try #require(resolvedControlMenu,
                                       "Positive control: the off-screen host must expose a menu")
        #expect(mount.visibleItems(in: controlMenu).map(\.title) == [controlTitle])
        try #require(projectFrame.maxY < standaloneFrame.minY)
        let gap = CGPoint(x: projectFrame.midX, y: (projectFrame.maxY + standaloneFrame.minY) / 2)
        #expect(try mount.menu(at: gap) == nil, "A gap must not borrow either row's menu")

        let common: [ChatRowMenuItem] = [.rename, .shareTranscript, .copyID, .exportTranscript]
        let projectItems = common + [.showInFinder, .newTask, .archive, .delete]
        let standaloneItems = common + [.archive, .pin, .delete]
        try expectItems(in: mount, frame: projectFrame, width: width, expected: projectItems, pinned: false)
        try expectItems(in: mount, frame: standaloneFrame, width: width, expected: standaloneItems, pinned: true)

        // Inspection never triggers a production action. In particular it
        // must not select a chat, write a transcript or confirm deletion.
        #expect(state.selectedSession == nil)
    }

    @Test("Selecting a native menu item invokes only that synthetic action")
    func routesSafeMenuItems() async throws {
        try requireNativeSidebarHost()
        let layout = Layout()
        let recorder = Recorder()
        let session = ChatSession(id: "menu-recorder-fixture", title: "Synthetic rename text")
        let actions = ChatRowMenuActions(
            copyID: .project(session), title: session.title, isPinned: false,
            onShare: { recorder.calls.append("share") },
            onExport: { recorder.calls.append("export") },
            onArchive: { recorder.calls.append("archive") },
            onDelete: { recorder.calls.append("delete") }
        )
        let view = measured(
            Color.clear.frame(width: 260, height: 32)
                .contentShape(Rectangle())
                .chatRowContextMenu(actions,
                                    isRenaming: Binding(get: { recorder.isRenaming },
                                                        set: { recorder.isRenaming = $0 }),
                                    renameText: Binding(get: { recorder.renameText },
                                                        set: { recorder.renameText = $0 })),
            .recorder, layout
        )
        .frame(width: 260, height: 180, alignment: .top)
        .coordinateSpace(name: Space.rows)
        let mount = Mount(view, width: 260)
        defer { mount.close() }
        try await waitForLayout(mount, layout, [.recorder])
        let frame = try #require(layout.frames[.recorder])
        let point = CGPoint(x: frame.midX, y: frame.midY)

        #expect(recorder.calls.isEmpty)
        #expect(!recorder.isRenaming)
        try select(.shareTranscript, in: mount, at: point)
        #expect(recorder.calls == ["share"])
        #expect(!recorder.isRenaming)
        try select(.rename, in: mount, at: point)
        #expect(recorder.calls == ["share"])
        #expect(recorder.isRenaming)
        #expect(recorder.renameText == session.title)
    }

    private func requireNativeSidebarHost() throws {
        // Defense in depth for direct invocations: the trait skips ordinary
        // runs; explicitly requested runs fail before touching AppKit/preferences
        // if the dedicated macOS account, home, or temp isolation is missing.
        try #require(ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_SIDEBAR_MENU"] == "1")
        try NativeMountedQATestHost.requireIsolated()
    }

    private func measured<V: View>(_ view: V, _ region: Region, _ layout: Layout) -> some View {
        view.onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(Space.rows))
        } action: { frame in
            layout.frames[region] = frame
        }
    }

    private func waitForLayout(_ mount: Mount, _ layout: Layout, _ expected: [Region]) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if expected.allSatisfy({ layout.frames[$0]?.isEmpty == false }) { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        try #require(expected.allSatisfy { layout.frames[$0]?.isEmpty == false },
                     "Missing native layout for \(expected)")
    }

    private func expectItems(in mount: Mount, frame: CGRect, width: Int,
                             expected: [ChatRowMenuItem], pinned: Bool) throws {
        try #require(abs(frame.width - CGFloat(width)) < 0.5)
        // Eight points from each edge are padding, not the one-letter label,
        // pin, clock, plus button, or avatar. Mid-row is the empty spacer.
        for x in [frame.minX + 8, frame.midX, frame.maxX - 8] {
            let point = CGPoint(x: x, y: frame.midY)
            let resolvedMenu = try mount.menu(at: point)
            let menu = try #require(resolvedMenu, "No row menu at \(point)")
            let titles = mount.visibleItems(in: menu).map(\.title)
            #expect(titles == expected.map { $0.buttonTitle(isPinned: pinned) },
                    "Wrong or incomplete native menu at \(point)")
        }
    }

    private func select(_ action: ChatRowMenuItem, in mount: Mount, at point: CGPoint) throws {
        // Never invoke a real row's menu item, copy, delete, or a responder-chain fallback.
        try #require(action == .shareTranscript || action == .rename)
        let resolvedMenu = try mount.menu(at: point)
        let menu = try #require(resolvedMenu)
        let matches = mount.visibleItems(in: menu).filter { $0.title == action.buttonTitle(isPinned: false) }
        try #require(matches.count == 1)
        let item = try #require(matches.first)
        let selector = try #require(item.action)
        let target = try #require(item.target, "Off-screen action must have its own target")
        let selected = withExtendedLifetime(menu) {
            NSApplication.shared.sendAction(selector, to: target, from: item)
        }
        #expect(selected)
    }

    @MainActor
    private final class Mount {
        let host: NSHostingView<AnyView>
        let window: NSWindow

        init<V: View>(_ view: V, width: Int) {
            _ = NSApplication.shared
            let rect = NSRect(x: -22000, y: -22000, width: CGFloat(width), height: 180)
            host = NSHostingView(rootView: AnyView(view))
            window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(rect.origin)
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        func menu(at point: CGPoint) throws -> NSMenu? {
            let hostPoint = NSPoint(x: host.bounds.minX + point.x,
                                    y: host.isFlipped ? host.bounds.minY + point.y : host.bounds.maxY - point.y)
            let location = host.convert(hostPoint, to: nil)
            try #require(window.windowNumber > 0)
            let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: location,
                                                       modifierFlags: [], timestamp: 0,
                                                       windowNumber: window.windowNumber, context: nil,
                                                       eventNumber: 0, clickCount: 1, pressure: 1))
            // AppKit's public menu query invokes the hosting view's positional
            // lookup, but does not start tracking or post an input event.
            return host.menu(for: event)
        }

        func visibleItems(in menu: NSMenu) -> [NSMenuItem] {
            menu.update()
            return menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }
        }
    }
}
