import AppKit
import Foundation
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Exact passive owner of a native file-menu action, not a browser tab key.
/// A selected path may not be redirected through a newly active window/chat.
package struct BrowserFileMenuOwner: Equatable {
    package let sceneID: UUID
    package let attachmentID: UUID
    package let localVisitID: UUID?
    package let backendVisit: WorkspaceSceneBackendVisit
    package let feedVisitID: UUID
    package let bridgeIdentity: ObjectIdentifier
    package let databaseVisitID: UUID
    package let scope: WorkspaceSceneSelectionScope
    private let rootBytes: Data

    package init(sceneID: UUID, attachmentID: UUID, localVisitID: UUID?,
                 backendVisit: WorkspaceSceneBackendVisit, feedVisitID: UUID,
                 bridgeIdentity: ObjectIdentifier, databaseVisitID: UUID,
                 scope: WorkspaceSceneSelectionScope, root: String) {
        self.sceneID = sceneID
        self.attachmentID = attachmentID
        self.localVisitID = localVisitID
        self.backendVisit = backendVisit
        self.feedVisitID = feedVisitID
        self.bridgeIdentity = bridgeIdentity
        self.databaseVisitID = databaseVisitID
        self.scope = scope
        rootBytes = Data(root.utf8)
    }

    /// Reject unowned or foreign native rows, even for Unicode aliases.
    /// - Input: Native row receipt and exact displayed root.
    /// - Output: Whether the row belongs to the captured owner.
    /// - What: Compare scene/chat/root bytes without resolving new authority.
    /// - Dependencies: PassiveTextPoolRowReceipt and WorkspaceSceneSelectionScope.
    package func admits(row: PassiveTextPoolRowReceipt, root: String) -> Bool {
        row.display.windowID == sceneID && !row.messageID.isEmpty
            && scope.chatID?.utf8.elementsEqual(row.display.chatID.utf8) == true
            && rootBytes == Data(root.utf8)
    }
}

/// A specific menu item's one-use original action. Neither changing its
/// coordinator's next menu nor selecting a different chat can retarget it.
@MainActor
package final class BrowserFileMenuAction {
    private let owner: BrowserFileMenuOwner
    private var currentOwner: (@MainActor () -> BrowserFileMenuOwner?)?
    private let sourceIsCurrent: @MainActor () -> Bool
    private let open: @MainActor (URL) -> Void

    package init(owner: BrowserFileMenuOwner, currentOwner: @escaping @MainActor () -> BrowserFileMenuOwner?,
                 sourceIsCurrent: @escaping @MainActor () -> Bool,
                 open: @escaping @MainActor (URL) -> Void) {
        self.owner = owner
        self.currentOwner = currentOwner
        self.sourceIsCurrent = sourceIsCurrent
        self.open = open
    }

    /// A stale or duplicate selection is inert. The original file URL is
    /// passed unchanged, with no second chooser or system-browser fallback.
    /// - Input: Original selected file URL.
    /// - Output: No return value; at most one captured dispatch.
    /// - What: Consume the receipt before rechecking its current owner and source.
    /// - Dependencies: BrowserFileMenuOwner and ChatFileOpenLogic.
    package func perform(fileURL: URL) {
        guard let resolve = currentOwner else { return }
        currentOwner = nil
        guard sourceIsCurrent(), resolve() == owner, fileURL.isFileURL,
              ChatFileOpenLogic.isPreviewableInBrowser(fileURL) else { return }
        open(fileURL)
    }
}

/// One native leaf binding epoch. A temporary missing or different row
/// must retire an existing menu even if that exact row returns later.
package struct BrowserFileMenuSourceEpoch {
    private struct Binding: Equatable {
        let row: PassiveTextPoolRowReceipt
        let root: Data
    }
    private var binding: Binding?
    package private(set) var id = UUID()

    package init() {}

    /// - Input: Current optional native row and displayed root.
    /// - Output: An updated epoch only when binding bytes change.
    /// - What: Nil, changed or restored sources cannot revive the previous menu.
    /// - Dependencies: Binding and UUID.
    package mutating func update(row: PassiveTextPoolRowReceipt?, root: String?) {
        let next = row.flatMap { row in root.map { Binding(row: row, root: Data($0.utf8)) } }
        guard binding != next else { return }
        binding = next
        id = UUID()
    }

    /// - Input: None; the native leaf is detached.
    /// - Output: A fresh generation with no retained binding.
    /// - What: Invalidate exactly this leaf pending action.
    /// - Dependencies: Binding and UUID.
    package mutating func retire() {
        binding = nil
        id = UUID()
    }
}

struct BrowserFileMenuNativeSource {
    let isCurrent: @MainActor () -> Bool
}

struct BrowserFileMenuCapture {
    let capture: @MainActor (NSWindow, PassiveTextPoolRowReceipt, String, BrowserFileMenuNativeSource) -> BrowserFileMenuAction?
}

private struct BrowserFileMenuCaptureKey: EnvironmentKey {
    static let defaultValue: BrowserFileMenuCapture? = nil
}

extension EnvironmentValues {
    var browserFileMenuCapture: BrowserFileMenuCapture? {
        get { self[BrowserFileMenuCaptureKey.self] }
        set { self[BrowserFileMenuCaptureKey.self] = newValue }
    }
}

extension BrowserFileMenuOwner {
    /// Capture only the exact current feed/scene and prepared connection.
    /// A real native event must also originate in that window.
    /// - Input: Active backend, feed, scene and optional native window.
    /// - Output: Exact prepared owner receipt or nil.
    /// - What: Validate original scene and connection without selecting a new destination.
    /// - Dependencies: WorkspaceSceneActionAdmissionRegistry and startupReadReceipt.
    @MainActor
    static func current(state: AppState, store: MessageStore, sceneID: UUID,
                        panel: WorkspacePanelVisibilityPresentation,
                        scene: WorkspaceSceneSelectionPresentation,
                        window: NSWindow? = nil) -> Self? {
        let backend = state.workspaceSceneBackendSelection
        guard let chatID = backend.scope.chatID, !chatID.isEmpty,
              let databaseVisitID = state.databaseBridge.db.startupReadReceipt?.guidanceVisitIdentity,
              WorkspaceSceneSelectionScope.sameBytes(chatID, store.currentSessionID),
              panel.ownerID == sceneID, scene.ownerID == sceneID,
              let attachmentID = panel.livePresentationID,
              (store.dbBridge as? DatabaseBridge) === state.databaseBridge,
              WorkspaceSceneSelectionPresentation.admitsActiveBackend(scene: scene, sceneID: sceneID,
                  panel: panel, backend: backend, bridge: state.databaseBridge) else { return nil }
        if let window {
            // Key status is a fence on the original native window, not a
            // lookup of another destination through NSApp.keyWindow.
            guard window.isKeyWindow,
                  let native = state.workspaceSceneActionAdmission.activeBackendSceneAttachment(
                    for: window, state: state),
                  native.sceneID == sceneID, native.attachmentID == attachmentID else { return nil }
        }
        return .init(sceneID: sceneID, attachmentID: attachmentID,
            localVisitID: panel.isPrimaryBacked ? nil : scene.selection?.visitID,
            backendVisit: state.workspaceSceneBackendVisit, feedVisitID: store.partsHydrationVisitID,
            bridgeIdentity: ObjectIdentifier(state.databaseBridge),
            databaseVisitID: databaseVisitID,
            scope: backend.scope, root: state.toolWorkingDirectory)
    }
}

extension ChatPanelView {
    /// Install the action factory on the immutable feed, not on the
    /// application-global notification center or a subsequently selected chat.
    /// - Input: Immutable displayed feed metadata.
    /// - Output: An owner-bound capture factory or nil.
    /// - What: Recheck original source/destination before navigation.
    /// - Dependencies: BrowserFileMenuOwner, BrowserFileMenuAction and prepareBrowserFile.
    @MainActor
    func browserFileMenuCapture(for display: PassiveChatDisplayCapture) -> BrowserFileMenuCapture? {
        let state = appState, store = messageStore
        guard let sceneID = passiveScrollSceneID, let panel = workspacePanelVisibility,
              let scene = composerCommandSceneSelection,
              display.confirmedChatID(chatID: store.currentSessionID, projectRoot: state.toolWorkingDirectory) != nil,
              let owner = BrowserFileMenuOwner.current(state: state, store: store, sceneID: sceneID,
                    panel: panel, scene: scene) else { return nil }
        return BrowserFileMenuCapture { [weak state, weak store, weak panel, weak scene] window, row, root, source in
            let resolve: @MainActor () -> BrowserFileMenuOwner? = { [weak state, weak store, weak panel, weak scene, weak window] in
                guard let state, let store, let panel, let scene, let window else { return nil }
                return BrowserFileMenuOwner.current(state: state, store: store, sceneID: sceneID,
                                                     panel: panel, scene: scene, window: window)
            }
            guard owner.admits(row: row, root: root), source.isCurrent(), resolve() == owner else { return nil }
            return BrowserFileMenuAction(owner: owner, currentOwner: resolve,
                                         sourceIsCurrent: source.isCurrent) { [weak state] file in
                guard let state, let target = state.prepareBrowserFile(file) else { return }
                let cast = state.webBrowserCast
                // This navigation receives the exact captured tab; later
                // selection changes cannot route it elsewhere.
                Task { await cast.navigate(to: target.url, displayName: target.url.lastPathComponent, for: target.config) }
            }
        }
    }
}

extension SelectableMarkdownTextView {
    /// Capture this native rendering pass and reject a detached/replaced
    /// leaf or a later pooled row generation before dispatch.
    /// - Input: Current rendered native text leaf.
    /// - Output: Updated optional origin callback.
    /// - What: Capture this exact row and reject later detached or recycled sources.
    /// - Dependencies: BrowserFileMenuSourceEpoch and BrowserFileMenuNativeSource.
    @MainActor
    func bindBrowserFileMenuOrigin(_ view: PathClickTextView) {
        guard let capture = browserFileMenuCapture, let receipt = view.renderPoolRowReceipt,
              let projectRoot else {
            view.browserFileMenuEpoch.update(row: nil, root: nil)
            view.browserFileMenuOrigin = nil
            return
        }
        view.browserFileMenuEpoch.update(row: receipt, root: projectRoot)
        view.browserFileMenuOrigin = { [weak view] window, currentRow in
            guard let view, view.window === window, currentRow == receipt else { return nil }
            let mountID = view.browserFileMenuEpoch.id
            let source = BrowserFileMenuNativeSource { [weak view, weak window] in
                guard let view, let window else { return false }
                return view.window === window && view.browserFileMenuEpoch.id == mountID
                    && view.renderPoolRowReceipt == receipt && view.browserFileMenuOrigin != nil
            }
            return capture.capture(window, receipt, projectRoot, source)
        }
    }
}

extension PathClickTextView {
    /// Invalidate pending actions when the native leaf is retired/reused.
    /// - Input: None; existing native leaf retirement.
    /// - Output: Cleared origin and a retired epoch.
    /// - What: Invalidate delayed item actions without changing the selected chat.
    /// - Dependencies: BrowserFileMenuSourceEpoch.
    @MainActor
    func retireBrowserFileMenuOrigin() {
        browserFileMenuEpoch.retire()
        browserFileMenuOrigin = nil
    }

    /// Both mouse and native delegate conversions use their original window.
    /// The bound action is frozen in the resulting NSMenuItem.
    /// - Input: Exact path, screen position and originating native window.
    /// - Output: Existing native menu with optional bound action.
    /// - What: Freeze the original source instead of reading future selection.
    /// - Dependencies: FileOpenMenuCoordinator and renderPoolRowReceipt.
    @MainActor
    func presentOwnedFileMenu(for path: String, at screen: NSPoint, from window: NSWindow) {
        let action = browserFileMenuOrigin?(window, renderPoolRowReceipt)
        menuCoordinator?.presentOpenWithMenu(for: path, at: screen, browserAction: action)
    }

    /// Convert the already window-relative mouse location to a screen point.
    /// - Input: Path and actual AppKit mouse event.
    /// - Output: Menu at converted screen point, or no action for a foreign event.
    /// - What: Keep the original native window for menu construction.
    /// - Dependencies: NSWindow.convertToScreen and presentOwnedFileMenu.
    @MainActor
    func presentOpenWithMenu(for path: String, at event: NSEvent) {
        guard let window, event.window === window else { return }
        let screen = window.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin
        presentOwnedFileMenu(for: path, at: screen, from: window)
    }
}
