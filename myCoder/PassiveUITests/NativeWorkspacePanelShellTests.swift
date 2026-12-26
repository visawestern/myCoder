import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import class SQLite.Connection
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

private enum PassiveShellSlot: Hashable, CaseIterable { case sidebar, center, projects, console, terminal, status }
private enum PassiveShellAction: Hashable { case projects, console, terminal, resizeSidebar, resizeConsole, placement, git, savedChat }

@MainActor
private final class PassiveShellReceipt {
    private final class WeakSlot {
        weak var view: NSTextField?
        init(_ view: NSTextField) { self.view = view }
    }
    private var slots: [PassiveShellSlot: [WeakSlot]] = [:]
    var actions: [PassiveShellAction: PrimitiveButtonStyleConfiguration] = [:]
    weak var panel: WorkspacePanelVisibilityPresentation?
    weak var scene: WorkspaceSceneSelectionPresentation?
    var savedChatButtonVisit: UUID?
    var disclosure: RightPanelSpoilerBinding?
    var disclosureLifetime: WorkspaceRightPanelDisclosureLifetime?

    func record(_ view: NSTextField, slot: PassiveShellSlot) {
        // A retiring overlay can receive a last update after a new bottom
        // marker mounts. Keep exact weak native instances, not a last writer.
        for key in Array(slots.keys) where key != slot {
            slots[key]?.removeAll { $0.view == nil || $0.view === view }
        }
        var current = slots[slot, default: []].filter { $0.view != nil }
        if !current.contains(where: { $0.view === view }) { current.append(WeakSlot(view)) }
        slots[slot] = current
    }

    func rect(_ slot: PassiveShellSlot, in window: NSWindow) -> CGRect? {
        admitted(slot, in: window)?.rect
    }

    // Absence is stronger than rect == nil: two overlapping markers,
    // clipping, or hidden attached views are not evidence of unmounting.
    func hasMounted(_ slot: PassiveShellSlot, in window: NSWindow) -> Bool {
        guard let content = window.contentView else { return false }
        return slots[slot, default: []].contains { entry in
            guard let view = entry.view else { return false }
            return view.window === window && view.isDescendant(of: content)
        }
    }

    private func admitted(_ slot: PassiveShellSlot, in window: NSWindow) -> (view: NSTextField, rect: CGRect)? {
        guard let content = window.contentView else { return nil }
        let contentBounds = content.convert(content.bounds, to: nil).insetBy(dx: -1, dy: -1)
        let candidates = slots[slot, default: []].compactMap { entry -> (view: NSTextField, rect: CGRect)? in
            guard let view = entry.view, view.window === window, view.isDescendant(of: content),
                  !view.isHiddenOrHasHiddenAncestor, let rect = alignmentRect(of: view),
                  contentBounds.contains(rect) else { return nil }
            return (view, rect)
        }
        // Never accept ambiguous old/new overlap or borrow a detached view.
        // The exact AppKit alignment content must still fit this window.
        return candidates.count == 1 ? candidates.first : nil
    }

    /// AppKit's alignment rectangle is the control's layout content.
    /// Convert from its actual superview coordinate space rather than
    /// assuming a fixed inset or relying on the represented outer frame.
    private func alignmentRect(of view: NSView) -> CGRect? {
        guard let parent = view.superview, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let layoutInParent = view.alignmentRect(forFrame: view.frame)
        let rect = parent.convert(layoutInParent, to: nil)
        guard rect.width > 0, rect.height > 0 else { return nil }
        return rect
    }

    func label(_ slot: PassiveShellSlot, in window: NSWindow) -> String? {
        admitted(slot, in: window)?.view.stringValue
    }

    /// Failure-only diagnostics for the synthetic shell. Raw and admitted
    /// geometry distinguish native clipping/teardown from a state mismatch.
    func diagnostic(in window: NSWindow) -> String {
        let content = window.contentView.map { $0.convert($0.bounds, to: nil) }
        let state = "visible=\(window.isVisible) primary=\(panel?.isPrimaryBacked == true) projects=\(panel?.showGoal == true) console=\(panel?.consoleVisible == true) terminal=\(panel?.showTerminal == true) native=\(panel?.livePresentationID != nil) disclosure=\(disclosureLifetime?.visitID != nil)"
        let geometry = PassiveShellSlot.allCases.map { slot -> String in
            let registered = slots[slot, default: []]
            let details = registered.map { entry -> String in
                guard let view = entry.view else { return "released" }
                let raw = view.convert(view.bounds, to: nil)
                let aligned = alignmentRect(of: view)
                return "id=\(ObjectIdentifier(view)),raw=\(raw),aligned=\(String(describing: aligned)),insets=\(view.alignmentRectInsets),attached=\(view.window === window),inContent=\(window.contentView.map { view.isDescendant(of: $0) } == true),hidden=\(view.isHiddenOrHasHiddenAncestor),label=\(view.stringValue)"
            }.joined(separator: ";")
            return "\(slot):registered=\(registered.count),inside=\(String(describing: rect(slot, in: window))),candidates=[\(details)]"
        }.joined(separator: " ")
        return "content=\(String(describing: content)) \(state) actions=\(actions.keys.map { String(describing: $0) }.sorted()) \(geometry)"
    }

    func trigger(_ action: PassiveShellAction) throws {
        let configuration = try #require(actions[action])
        configuration.trigger()
    }
}

@MainActor
private struct PassiveShellMarker: NSViewRepresentable {
    let receipt: PassiveShellReceipt
    let slot: PassiveShellSlot
    let label: String

    func makeNSView(context: Context) -> NSTextField {
        let view = NSTextField(labelWithString: label)
        receipt.record(view, slot: slot)
        return view
    }

    func updateNSView(_ view: NSTextField, context: Context) {
        view.stringValue = label
        receipt.record(view, slot: slot)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }
}

@MainActor
private struct PassiveShellControlStyle: PrimitiveButtonStyle {
    let receipt: PassiveShellReceipt
    let action: PassiveShellAction
    var selectionVisit: UUID? = nil

    func makeBody(configuration: Configuration) -> some SwiftUI.View {
        configuration.label.onAppear {
            receipt.actions[action] = configuration
            if action == .savedChat { receipt.savedChatButtonVisit = selectionVisit }
        }
    }
}

@MainActor @Observable
private final class PassiveShellMemory {
    var sidebarWidth = SidebarResizeLogic.defaultWidth
    var consoleWidth = SidebarResizeLogic.consoleDefaultWidth
    var placement = ConsolePlacement.rightSidebar
}

@MainActor
private struct PassiveShellBackend {
    let bridge: DatabaseBridge
    let selection: WorkspaceSceneSelectionSnapshot
    let visit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 0)

    var disclosure: WorkspaceRightPanelSpoilerPresentation.Backend {
        .init(selection: selection, visit: visit, bridge: bridge)
    }
}

/// The ordinary layout shells and actual native resize handles, with only
/// literal leaf views and in-memory settings. No AppState or active panel
/// content. Fixture buttons invoke the same passive owner transitions.
@MainActor
private struct PassiveShellScene: SwiftUI.View {
    @Environment(WorkspaceSidebarVisibility.self) private var sidebarVisibility
    @Environment(WorkspacePanelWidthPresentation.self) private var widths
    @Environment(WorkspaceConsolePlacementPresentation.self) private var placement
    @Environment(WorkspacePanelVisibilityPresentation.self) private var panel
    @Environment(WorkspaceSceneSelectionPresentation.self) private var scene
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    let memory: PassiveShellMemory
    let backend: PassiveShellBackend
    let receipt: PassiveShellReceipt
    var alternate: (workspace: Workspace, home: ChatSession, other: ChatSession)? = nil

    private var admitsBackend: Bool {
        scene.allowsActiveBackend(backend: backend.selection, sceneID: sceneID,
                                  bridge: backend.bridge, isPrimary: panel.isPrimaryBacked)
    }

    private var sidebarWidth: SwiftUI.Binding<Double> {
        widths.binding(for: .sidebar, persisted: SwiftUI.Binding(get: { memory.sidebarWidth }, set: { memory.sidebarWidth = $0 }))
    }

    private var consoleWidth: SwiftUI.Binding<Double> {
        widths.binding(for: .console, persisted: SwiftUI.Binding(get: { memory.consoleWidth }, set: { memory.consoleWidth = $0 }))
    }

    private var appearance: SidebarResizeHandle.Appearance {
        .init(border: .gray, label: "Fixture resize", hint: "Fixture width")
    }

    var body: some SwiftUI.View {
        WorkspacePanelShell(sidebarVisible: sidebarVisibility.isVisible, sidebarWidth: sidebarWidth,
            admitsActiveWorkspace: { admitsBackend }, showingProjects: { panel.showGoal }, consoleVisible: { panel.consoleVisible },
            hasSelectedChat: { backend.selection.scope.chatID != nil },
            borderColor: .gray, backgroundColor: .white, chatExportWindowID: nil,
            sidebar: { sidebar },
            sidebarResize: {
                SidebarResizeHandle(width: sidebarWidth, minWidth: SidebarResizeLogic.minWidth,
                    maxWidth: SidebarResizeLogic.maxWidth, defaultWidth: SidebarResizeLogic.defaultWidth, appearance: appearance)
            },
            center: {
                if admitsBackend {
                    activeCenter
                } else {
                    slot(.center, label: "Saved-only")
                }
            },
            rightProjects: { PassiveShellDisclosure(backend: backend, receipt: receipt) })
            .onAppear {
                widths.seed(sidebar: memory.sidebarWidth, console: memory.consoleWidth)
                placement.seed(memory.placement)
                scene.observeBackend(backend.selection, sceneID: sceneID, bridge: backend.bridge,
                                     isPrimary: panel.isPrimaryBacked)
                receipt.panel = panel
                receipt.scene = scene
            }
    }

    private var sidebar: some SwiftUI.View {
        slot(.sidebar).overlay(alignment: .top) {
            if !panel.isPrimaryBacked, let alternate, let visit = scene.selection?.visitID,
               panel.livePresentationID != nil {
                let local = WorkspaceSidebarLocalSelection(holder: scene, panel: panel, sceneID: sceneID,
                    bridge: backend.bridge, backend: backend.selection)
                let next = local.isChatSelected(alternate.home, workspace: alternate.workspace)
                    ? alternate.other : alternate.home
                WorkspaceSidebarSelectionButton(selection: local.chatAction(next, workspace: alternate.workspace)) {
                    Text(next.title)
                }
                .buttonStyle(PassiveShellControlStyle(receipt: receipt, action: .savedChat, selectionVisit: visit))
                .id(visit)
            }
        }
    }

    private var activeCenter: some SwiftUI.View {
        WorkspaceCenterPanelShell(consoleWidth: consoleWidth, borderColor: .gray,
                    consoleSessionID: { place in
                        placement.sessionID(at: place, visible: panel.consoleVisible, persisted: memory.placement,
                                            selected: backend.selection.scope.chatID)
                    }, terminalVisible: { panel.showTerminal },
                    top: { toolbar },
                    main: { slot(.center) },
                    consoleResize: {
                        SidebarResizeHandle(width: consoleWidth, minWidth: SidebarResizeLogic.consoleMinWidth,
                            maxWidth: SidebarResizeLogic.consoleMaxWidth, defaultWidth: SidebarResizeLogic.consoleDefaultWidth,
                            trailingPanel: true, appearance: appearance)
                    },
                    console: { id in slot(.console, label: id) },
                    terminal: { slot(.terminal) },
                    status: { slot(.status).frame(height: 24) })
    }

    private var toolbar: some SwiftUI.View {
        HStack(spacing: 6) {
            control("P", .projects) { panel.showGoal.toggle() }
            control("C", .console) { panel.activateConsole(.toolbar(hasSelectedChat: true)) }
            control("T", .terminal) { panel.showTerminal.toggle() }
            control("L+", .resizeSidebar) {
                sidebarWidth.wrappedValue = SidebarResizeLogic.applyDrag(current: sidebarWidth.wrappedValue, translation: 60)
            }
            control("R+", .resizeConsole) {
                consoleWidth.wrappedValue = SidebarResizeLogic.applyTrailingDrag(current: consoleWidth.wrappedValue, translation: -80)
            }
            control("Move", .placement) {
                placement.move(persisted: memory.placement) { memory.placement = $0 }
            }
        }
        .frame(height: 40)
    }

    private func control(_ title: String, _ action: PassiveShellAction, perform: @escaping () -> Void) -> some SwiftUI.View {
        Button(title, action: perform).buttonStyle(PassiveShellControlStyle(receipt: receipt, action: action))
    }

    private func slot(_ slot: PassiveShellSlot, label: String = "Passive fixture") -> some SwiftUI.View {
        PassiveShellMarker(receipt: receipt, slot: slot, label: label).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
private struct PassiveShellDisclosure: SwiftUI.View {
    @Environment(WorkspaceRightPanelSpoilerPresentation.self) private var owner
    @Environment(WorkspaceSceneSelectionPresentation.self) private var scene
    @Environment(WorkspacePanelVisibilityPresentation.self) private var panel
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @State private var lifetime = WorkspaceRightPanelDisclosureLifetime()
    let backend: PassiveShellBackend
    let receipt: PassiveShellReceipt

    private struct Display: Equatable {
        let mount: UUID?
        let native: UUID?
        let git: Bool
        let terminal: Bool
    }

    var body: some SwiftUI.View {
        let binding = owner.binding(scene: scene, panel: panel, sceneID: sceneID, lifetime: lifetime) { backend.disclosure }
        let display = Display(mount: lifetime.visitID, native: panel.livePresentationID,
                              git: binding.isCollapsed(.git), terminal: binding.isCollapsed(.terminal))
        VStack {
            PassiveShellMarker(receipt: receipt, slot: .projects,
                label: "git:\(display.git) terminal:\(display.terminal)")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if display.mount != nil, display.native != nil {
                Button("Git disclosure") { binding.toggle(.git) }
                    .buttonStyle(PassiveShellControlStyle(receipt: receipt, action: .git))
            }
        }
        .onAppear { lifetime.appear() }
        .onDisappear {
            lifetime.disappear()
            _ = receipt.actions.removeValue(forKey: .git)
        }
        .onChange(of: display, initial: true) { _, _ in
            receipt.disclosure = binding
            receipt.disclosureLifetime = lifetime
        }
    }
}

private final class PassiveShellWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Actual passive workspace panel shells", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeWorkspacePanelShellTests {
    @Test("Two real scene shells preserve independent panel geometry, placement and disclosure on actual mounts")
    func mountedPanelShells() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let root = "/synthetic/panel-shell"
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory)
        try db.insertProject(id: root, name: "Fixture", path: root)
        try db.insertSession(id: "fixture-chat", projectId: root, title: "Saved", directory: root)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let selection = WorkspaceSceneSelectionSnapshot(scope: .init(projectID: root, projectPath: root,
            chatID: "fixture-chat", chatDirectory: root), projectTitle: "Fixture", chatTitle: "Saved")
        let backend = PassiveShellBackend(bridge: bridge, selection: selection)
        let memory = PassiveShellMemory()
        let backing = WorkspacePanelVisibilityPresentation(ownerID: UUID(), initiallyShowingProjects: true)
        let registry = WorkspacePanelPresentationRegistry()
        let first = PassiveShellReceipt(), second = PassiveShellReceipt()
        let a = mount(PassiveShellScene(memory: memory, backend: backend, receipt: first)
            .modifier(WorkspaceSidebarSceneScope(databaseBridge: bridge, panelRegistry: registry,
                      panelBacking: backing, initialSelection: selection)), offset: 0)
        defer { close(a) }
        try await wait([a], stage: "A initial project slot and disclosure ready", receipts: [first]) {
            near(first.rect(.projects, in: a)?.width, 300) && first.actions[.git] != nil
        }
        let b = mount(PassiveShellScene(memory: memory, backend: backend, receipt: second)
            .modifier(WorkspaceSidebarSceneScope(databaseBridge: bridge, panelRegistry: registry,
                      panelBacking: backing, initialSelection: selection)), offset: 1200)
        defer { close(b) }
        try await wait([a, b], stage: "A/B seeded widths and B project slot", receipts: [first, second]) {
            near(first.rect(.sidebar, in: a)?.width, 260) && near(second.rect(.sidebar, in: b)?.width, 260)
                && near(second.rect(.projects, in: b)?.width, 300) && second.actions[.resizeConsole] != nil
        }
        let panelA = try #require(first.panel), panelB = try #require(second.panel)
        #expect(panelA !== panelB && panelA.isPrimaryBacked && !panelB.isPrimaryBacked)
        #expect(first.rect(.console, in: a) == nil && second.rect(.console, in: b) == nil)

        try second.trigger(.projects)
        try await wait([a, b], stage: "B projects closed and disclosure unmounted", receipts: [first, second]) {
            second.rect(.projects, in: b) == nil && second.actions[.git] == nil
        }
        let baseline = try #require(second.rect(.center, in: b))
        try second.trigger(.console)
        try await wait([a, b], stage: "B right console overlays unchanged center", receipts: [first, second]) {
            same(second.rect(.center, in: b), baseline)
                && near(second.rect(.console, in: b)?.width, 380)
                && near(second.rect(.console, in: b)?.maxX, baseline.maxX)
        }
        #expect(near(first.rect(.projects, in: a)?.width, 300) && first.rect(.console, in: a) == nil)
        try second.trigger(.resizeConsole)
        try await wait([a, b], stage: "B right console width 460 unchanged center", receipts: [first, second]) {
            same(second.rect(.center, in: b), baseline) && near(second.rect(.console, in: b)?.width, 460)
        }
        #expect(memory.consoleWidth == 460)
        try second.trigger(.placement)
        try await wait([a, b], stage: "B bottom console height 220 and center reduction", receipts: [first, second]) {
            near(second.rect(.console, in: b)?.height, 220)
                && near(second.rect(.console, in: b)?.width, baseline.width)
                && near(second.rect(.center, in: b)?.height, baseline.height - 221)
        }
        #expect(second.label(.console, in: b) == "fixture-chat" && memory.placement == .bottomPanel)
        try second.trigger(.terminal)
        try await wait([a, b], stage: "B console and bottom terminal heights", receipts: [first, second]) {
            near(second.rect(.terminal, in: b)?.height, 240)
                && near(second.rect(.center, in: b)?.height, baseline.height - 462)
                && near(second.rect(.console, in: b)?.height, 220)
        }
        #expect(first.rect(.terminal, in: a) == nil)

        try second.trigger(.projects)
        try await wait([a, b], stage: "B projects replace console and new disclosure ready", receipts: [first, second]) {
            near(second.rect(.projects, in: b)?.width, 300) && second.rect(.console, in: b) == nil
                && second.actions[.git] != nil && second.label(.projects, in: b) == "git:false terminal:false"
        }
        try second.trigger(.git)
        try await wait([a, b], stage: "B exact git disclosure toggled", receipts: [first, second]) { second.label(.projects, in: b) == "git:true terminal:false" }
        #expect(first.label(.projects, in: a) == "git:false terminal:false")
        let oldBinding = try #require(second.disclosure)
        let oldLifetime = try #require(second.disclosureLifetime)
        let oldVisit = try #require(oldLifetime.visitID)
        try second.trigger(.projects)
        try await wait([a, b], stage: "B project slot closes and old disclosure revoked", receipts: [first, second]) {
            second.rect(.projects, in: b) == nil && oldLifetime.visitID == nil && second.actions[.git] == nil
        }
        try second.trigger(.projects)
        try await wait([a, b], stage: "B project slot reopens with retained disclosure", receipts: [first, second]) {
            near(second.rect(.projects, in: b)?.width, 300)
                && second.label(.projects, in: b) == "git:true terminal:false"
                && second.disclosureLifetime?.visitID != nil && second.disclosureLifetime?.visitID != oldVisit
                && second.actions[.git] != nil
        }
        oldBinding.toggle(.terminal)
        try await Task.sleep(for: .milliseconds(30))
        #expect(second.label(.projects, in: b) == "git:true terminal:false")
        try second.trigger(.resizeSidebar)
        try await wait([a, b], stage: "B sidebar width 320 and A remains 260", receipts: [first, second]) {
            near(second.rect(.sidebar, in: b)?.width, 320) && near(first.rect(.sidebar, in: a)?.width, 260)
        }
        #expect(memory.sidebarWidth == 320)

        // Primary's original width/placement remains seeded, despite B's
        // writes to this explicit in-memory persistence substitute.
        try first.trigger(.console)
        try await wait([a, b], stage: "A console keeps original width and placement", receipts: [first, second]) {
            near(first.rect(.console, in: a)?.width, 380)
                && (first.rect(.console, in: a)?.height ?? 0) > 220
                && second.label(.projects, in: b) == "git:true terminal:false"
        }
        close(a)
        try await wait([b], stage: "B panel geometry survives A close", receipts: [second]) {
            near(second.rect(.sidebar, in: b)?.width, 320)
                && near(second.rect(.terminal, in: b)?.height, 240)
                && second.label(.projects, in: b) == "git:true terminal:false"
        }
        #expect(panelB.showGoal && panelB.showTerminal && !panelB.consoleVisible)
    }

    @Test("A real secondary saved-chat button gates the two native panel shells without changing its peer")
    func secondarySelectionGatesMountedPanels() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let path = "/synthetic/panel-admission"
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db)
        let workspace = Workspace(id: "panel-project", name: "Fixture", path: path)
        let home = ChatSession(id: "panel-home", title: "Home", directory: path)
        let other = ChatSession(id: "panel-other", title: "Other", directory: path)
        try db.insertProject(id: workspace.id, name: workspace.name, path: path)
        try db.insertSession(id: home.id, projectId: workspace.id, title: home.title, directory: path)
        try db.insertSession(id: other.id, projectId: workspace.id, title: other.title, directory: path)
        try sql.execute("PRAGMA query_only = ON")
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: path))
        let selection = WorkspaceSceneSelectionSnapshot(workspace: workspace, session: home)
        let backend = PassiveShellBackend(bridge: bridge, selection: selection)
        let memory = PassiveShellMemory()
        let backing = WorkspacePanelVisibilityPresentation(ownerID: UUID(), initiallyShowingProjects: true)
        let registry = WorkspacePanelPresentationRegistry()
        let first = PassiveShellReceipt(), second = PassiveShellReceipt()
        let options = (workspace: workspace, home: home, other: other)
        let a = mount(PassiveShellScene(memory: memory, backend: backend, receipt: first, alternate: options)
            .modifier(WorkspaceSidebarSceneScope(databaseBridge: bridge, panelRegistry: registry,
                      panelBacking: backing, initialSelection: selection)), offset: 0)
        defer { close(a) }
        try await wait([a], stage: "primary projects mounted", receipts: [first]) {
            near(first.rect(.projects, in: a)?.width, 300)
        }
        let b = mount(PassiveShellScene(memory: memory, backend: backend, receipt: second, alternate: options)
            .modifier(WorkspaceSidebarSceneScope(databaseBridge: bridge, panelRegistry: registry,
                      panelBacking: backing, initialSelection: selection)), offset: 1200)
        defer { close(b) }
        try await wait([a, b], stage: "secondary projects and current real row", receipts: [first, second]) {
            near(second.rect(.projects, in: b)?.width, 300) && second.actions[.savedChat] != nil
                && second.actions[.terminal] != nil && second.savedChatButtonVisit == second.scene?.selection?.visitID
        }
        let panelA = try #require(first.panel), panelB = try #require(second.panel)
        let sceneA = try #require(first.scene), sceneB = try #require(second.scene)
        let visitA = try #require(sceneA.selection), original = try #require(sceneB.selection)
        let nativeA = try #require(panelA.livePresentationID)
        #expect(panelA.isPrimaryBacked && !panelB.isPrimaryBacked)
        let stale = try #require(second.actions[.savedChat])
        try second.trigger(.terminal) // Same panel owner transition as the toolbar, inert leaf.
        try await wait([a, b], stage: "secondary inert terminal mounted", receipts: [first, second]) {
            near(second.rect(.terminal, in: b)?.height, 240)
        }
        try second.trigger(.savedChat) // Actual production sidebar Button and its captured local permit.
        try await wait([a, b], stage: "saved mismatch removes secondary active slots", receipts: [first, second]) {
            sceneB.selection?.snapshot.scope.chatID == other.id && second.label(.center, in: b) == "Saved-only"
                && !second.hasMounted(.projects, in: b) && !second.hasMounted(.terminal, in: b)
                && !second.hasMounted(.console, in: b) && sceneB.selection?.visitID == second.savedChatButtonVisit
        }
        let away = try #require(sceneB.selection)
        #expect(panelB.showGoal && panelB.showTerminal && !panelB.consoleVisible)
        try second.trigger(.savedChat)
        try await wait([a, b], stage: "fresh matching row restores only secondary slots", receipts: [first, second]) {
            sceneB.selection?.snapshot.scope == selection.scope && near(second.rect(.projects, in: b)?.width, 300)
                && near(second.rect(.terminal, in: b)?.height, 240) && second.label(.center, in: b) == "Passive fixture"
        }
        let returned = try #require(sceneB.selection)
        let nativeB = try #require(panelB.livePresentationID)
        let restoredProjects = try #require(second.rect(.projects, in: b))
        let restoredTerminal = try #require(second.rect(.terminal, in: b))
        let restoredCenter = try #require(second.rect(.center, in: b))
        #expect(returned.visitID != original.visitID && returned.visitID != away.visitID)
        // An obsolete Other button must not borrow the fresh same-scope Home
        // visit. Invoke it only now, so earlier rejection cannot consume it.
        stale.trigger()
        try await Task.sleep(for: .milliseconds(30))
        b.contentView?.layoutSubtreeIfNeeded()
        b.displayIfNeeded()
        #expect(sceneB.selection == returned && panelB.livePresentationID == nativeB)
        #expect(same(second.rect(.projects, in: b), restoredProjects)
            && same(second.rect(.terminal, in: b), restoredTerminal)
            && same(second.rect(.center, in: b), restoredCenter))
        #expect(panelB.showGoal && panelB.showTerminal && !panelB.consoleVisible)
        #expect(sceneA.selection == visitA && panelA.livePresentationID == nativeA)
        #expect(near(first.rect(.projects, in: a)?.width, 300) && !first.hasMounted(.terminal, in: a))
        #expect(backing.showGoal && !backing.showTerminal && !backing.consoleVisible)
        #expect(db.startupReadReceipt == generation)
    }

    private func near(_ value: CGFloat?, _ expected: CGFloat) -> Bool {
        value.map { abs($0 - expected) <= 1 } == true
    }

    private func same(_ value: CGRect?, _ expected: CGRect) -> Bool {
        guard let value else { return false }
        return near(value.minX, expected.minX) && near(value.minY, expected.minY)
            && near(value.width, expected.width) && near(value.height, expected.height)
    }

    private func mount<V: SwiftUI.View>(_ content: V, offset: CGFloat) -> NSWindow {
        let frame = NSRect(x: -20_000 - offset, y: -20_000, width: 1100, height: 850)
        let window = PassiveShellWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func wait(_ windows: [NSWindow], stage: String, receipts: [PassiveShellReceipt],
                      until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            for window in windows {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        if !predicate() {
            print("A01 passive shell fixture failed at: \(stage)")
            for (index, pair) in zip(windows, receipts).enumerated() {
                print("fixture \(index): \(pair.1.diagnostic(in: pair.0))")
            }
        }
        try #require(predicate(), "Panel shell stage: \(stage)")
    }
}
