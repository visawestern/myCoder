import AppKit
import Foundation
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Native NSMenu construction and actual selector dispatch, with an injected
/// owner and output recorder. No key window, popup, chooser, LaunchServices,
/// Finder, browser, provider or AppState is constructed.
@MainActor
@Suite("Native file menu original-owner delivery", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
           && ProcessInfo.processInfo.environment["MYCODER_NATIVE_FILE_MENU_OWNER"] == "1"))
struct NativeFileBrowserMenuOwnerTests {
    @Test("Actual internal browser selector retains exact URL and denies stale prior menu")
    func dispatchesExactMenuOnce() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let coordinator = makeCoordinator()
        var current = fixture.owner
        var delivered: [URL] = []
        func action(_ origin: BrowserFileMenuOwner) -> BrowserFileMenuAction {
            BrowserFileMenuAction(owner: origin, currentOwner: { current }, sourceIsCurrent: { true },
                                  open: { delivered.append($0) })
        }
        let first = try menuItem(coordinator, file: fixture.file, action: action(current))
        current = fixture.otherOwner
        let second = try menuItem(coordinator, file: fixture.file, action: action(current))
        try dispatch(first)
        #expect(delivered.isEmpty)
        try dispatch(second)
        try dispatch(second)
        #expect(delivered.map(\.absoluteString) == [fixture.file.absoluteString])
        #expect(fixture.file.absoluteString.contains("%23"))
        #expect(fixture.file.absoluteString.contains("%20"))
        let unowned = try menuItem(coordinator, file: fixture.file, action: nil)
        #expect(unowned.action == nil && !unowned.isEnabled)
        #expect(delivered.count == 1)
    }

    @Test("Every changed owner stamp and a stale round trip deny the actual selector")
    func retiredOwnersCannotDispatch() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let coordinator = makeCoordinator()
        for replacement in fixture.revokedOwners {
            var live: BrowserFileMenuOwner? = fixture.owner
            var delivered: [URL] = []
            let binding = BrowserFileMenuAction(owner: fixture.owner, currentOwner: { live },
                sourceIsCurrent: { true }, open: { delivered.append($0) })
            let item = try menuItem(coordinator, file: fixture.file, action: binding)
            live = replacement
            try dispatch(item)
            #expect(delivered.isEmpty)
            live = fixture.owner
            try dispatch(item)
            #expect(delivered.isEmpty)
        }
        let roundTrip = fixture.ownerReplacing(backend: .init(projectOwnershipEpoch: fixture.owner.backendVisit.projectOwnershipEpoch,
                                                             chatOwnershipEpoch: 3))
        var current = fixture.owner
        var opened = false
        let action = BrowserFileMenuAction(owner: fixture.owner, currentOwner: { current },
                                           sourceIsCurrent: { true }, open: { _ in opened = true })
        let item = try menuItem(coordinator, file: fixture.file, action: action)
        current = fixture.otherOwner
        current = roundTrip
        try dispatch(item)
        #expect(!opened)
    }

    @Test("A retired native source cannot dispatch even while the owner stays identical")
    func retiredSourceCannotDispatch() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let row = PassiveTextPoolRowReceipt(display: .init(windowID: fixture.owner.sceneID,
            chatID: "caf\u{00E9}", displayGeneration: UUID()), messageID: "message")
        var source = BrowserFileMenuSourceEpoch()
        source.update(row: row, root: fixture.root.path)
        let first = source.id
        source.update(row: row, root: fixture.root.path)
        #expect(source.id == first)
        var delivered: [URL] = []
        let coordinator = makeCoordinator()
        let binding = BrowserFileMenuAction(owner: fixture.owner, currentOwner: { fixture.owner },
            sourceIsCurrent: { source.id == first }, open: { delivered.append($0) })
        let item = try menuItem(coordinator, file: fixture.file, action: binding)
        source.update(row: nil, root: nil)
        source.update(row: row, root: fixture.root.path)
        #expect(source.id != first)
        try dispatch(item)
        #expect(delivered.isEmpty)
        let second = source.id
        let secondBinding = BrowserFileMenuAction(owner: fixture.owner, currentOwner: { fixture.owner },
            sourceIsCurrent: { source.id == second }, open: { delivered.append($0) })
        let secondItem = try menuItem(coordinator, file: fixture.file, action: secondBinding)
        source.retire()
        source.update(row: row, root: fixture.root.path)
        #expect(source.id != second)
        try dispatch(secondItem)
        #expect(delivered.isEmpty)
        let third = source.id
        let fresh = BrowserFileMenuAction(owner: fixture.owner, currentOwner: { fixture.owner },
            sourceIsCurrent: { source.id == third }, open: { delivered.append($0) })
        try dispatch(menuItem(coordinator, file: fixture.file, action: fresh))
        #expect(delivered == [fixture.file])
    }

    @Test("A native row and root cannot borrow a Unicode-equivalent owner")
    func rowOwnershipUsesExactBytes() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let exact = PassiveTextPoolRowReceipt(display: .init(windowID: fixture.owner.sceneID,
            chatID: "caf\u{00E9}", displayGeneration: UUID()), messageID: "message")
        let alias = PassiveTextPoolRowReceipt(display: .init(windowID: fixture.owner.sceneID,
            chatID: "cafe\u{0301}", displayGeneration: exact.display.displayGeneration), messageID: "message")
        let foreign = PassiveTextPoolRowReceipt(display: .init(windowID: UUID(),
            chatID: exact.display.chatID, displayGeneration: exact.display.displayGeneration), messageID: "message")
        #expect(exact.display.chatID == alias.display.chatID)
        #expect(fixture.owner.admits(row: exact, root: fixture.root.path))
        #expect(!fixture.owner.admits(row: alias, root: fixture.root.path))
        #expect(!fixture.owner.admits(row: foreign, root: fixture.root.path))
        #expect(!fixture.owner.admits(row: exact, root: fixture.root.path + "/different"))
    }

    private func makeCoordinator() -> FileOpenMenuCoordinator {
        let coordinator = FileOpenMenuCoordinator()
        coordinator.localize = { LocalizationRuntime.t($0, language: .english) }
        coordinator.applicationCandidates = { _ in (default: nil, others: []) }
        return coordinator
    }

    private func menuItem(_ coordinator: FileOpenMenuCoordinator, file: URL,
                          action: BrowserFileMenuAction?) throws -> NSMenuItem {
        var captured: NSMenu?
        coordinator.menuPresenter = { menu, _ in captured = menu }
        defer { coordinator.menuPresenter = nil }
        coordinator.presentOpenWithMenu(for: file.path, at: .zero, browserAction: action)
        return try #require(captured?.items.first?.submenu?.items.first {
            $0.title == "Open in Internal Browser"
        })
    }

    private func dispatch(_ item: NSMenuItem) throws {
        let app = NSApplication.shared
        let selector = try #require(item.action)
        let target = try #require(item.target)
        try #require(app.sendAction(selector, to: target, from: item))
    }

    @MainActor
    private final class Fixture {
        let root: URL
        let file: URL
        let owner: BrowserFileMenuOwner
        private let bridge: NSObject
        private let foreignBridge = NSObject()

        init() throws {
            let env = ProcessInfo.processInfo.environment
            try #require(TestRunDetector.isRunningTests && env["MIMO_TEST_MODE"] == "1")
            let scratch = WebToolProtocolEmulator.resolvedPath(try #require(env["MYCODER_TEST_TMP"]))
            try #require(scratch.hasPrefix("/private/tmp/") || scratch.hasPrefix("/private/var/folders/"))
            let log = try #require(AppLog.scopedTestLogDestination)
            let logRoot = log.deletingLastPathComponent().deletingLastPathComponent().path
            try #require(WebToolProtocolEmulator.resolvedPath(logRoot) == scratch)
            let createdRoot = URL(fileURLWithPath: scratch, isDirectory: true)
                .appendingPathComponent("file-menu-owner-" + UUID().uuidString, isDirectory: true)
            let ownerBridge = NSObject()
            root = createdRoot
            bridge = ownerBridge
            file = createdRoot.appendingPathComponent("мои #файлы.html")
            owner = .init(sceneID: UUID(), attachmentID: UUID(), localVisitID: UUID(),
                          backendVisit: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1),
                          feedVisitID: UUID(), bridgeIdentity: ObjectIdentifier(ownerBridge),
                          databaseVisitID: UUID(), scope: .init(projectID: "p", projectPath: createdRoot.path,
                              chatID: "caf\u{00E9}", chatDirectory: createdRoot.path), root: createdRoot.path)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            do { try "<html>file-menu owner fixture</html>".write(to: file, atomically: true, encoding: .utf8) }
            catch {
                close()
                throw error
            }
        }

        var otherOwner: BrowserFileMenuOwner {
            ownerReplacing(scene: UUID(), attachment: UUID(),
                           scope: .init(projectID: "other", projectPath: root.path,
                                        chatID: "other", chatDirectory: root.path))
        }

        var revokedOwners: [BrowserFileMenuOwner?] {
            [nil, otherOwner, ownerReplacing(attachment: UUID()), ownerReplacing(local: UUID()),
             ownerReplacing(backend: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)),
             ownerReplacing(feed: UUID()), ownerReplacing(bridgeID: ObjectIdentifier(foreignBridge)),
             ownerReplacing(database: UUID()),
             ownerReplacing(scope: .init(projectID: "p", projectPath: root.path,
                                          chatID: "cafe\u{0301}", chatDirectory: root.path)),
             ownerReplacing(rootPath: root.path + "/other")]
        }

        func ownerReplacing(scene: UUID? = nil, attachment: UUID? = nil, local: UUID? = nil,
                            backend: WorkspaceSceneBackendVisit? = nil, feed: UUID? = nil,
                            bridgeID: ObjectIdentifier? = nil, database: UUID? = nil,
                            scope: WorkspaceSceneSelectionScope? = nil, rootPath: String? = nil) -> BrowserFileMenuOwner {
            .init(sceneID: scene ?? owner.sceneID, attachmentID: attachment ?? owner.attachmentID,
                  localVisitID: local ?? owner.localVisitID, backendVisit: backend ?? owner.backendVisit,
                  feedVisitID: feed ?? owner.feedVisitID, bridgeIdentity: bridgeID ?? owner.bridgeIdentity,
                  databaseVisitID: database ?? owner.databaseVisitID, scope: scope ?? owner.scope,
                  root: rootPath ?? root.path)
        }

        func close() {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Could not remove the private file-menu fixture: \(error)") }
        }
    }
}
