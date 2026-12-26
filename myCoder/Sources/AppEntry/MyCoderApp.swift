import SwiftUI
import Foundation
import AppKit
import Darwin



@main
struct MyCoderApp: App {
    @StateObject private var process = MyCoderAppProcess()
    @NSApplicationDelegateAdaptor(MyCoderAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup(id: WorkspaceScene.id) {
            WorkspaceScene(process: process, registry: appDelegate.windows)
        }
        .defaultSize(width: 1200, height: 750)
        // Компактная строка заголовка без системной надписи: вкладки чатов живут
        // в контенте окна сразу под ней (NativeTitlebarTabsContent) — в
        // фиксированной высоте тулбара два ряда вкладок система прятала.
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands {
            CommandGroup(replacing: .pasteboard) {
                Button(L.t(AppLocalizationKey.locCut)) {
                    NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("x", modifiers: .command)

                Button(L.t(AppLocalizationKey.locCopy)) {
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("c", modifiers: .command)

                Button(L.t(AppLocalizationKey.locPaste)) {
                    WindowPasteMenu.perform(forKeyWindow: NSApp?.keyWindow, coordinatorForWindow: {
                        appDelegate.windows.state(for: $0)?.uiServices.paste
                    }, admitsWindow: admitsWorkspacePasteWindow)
                }
                .keyboardShortcut("v", modifiers: .command)

                Divider()

                // Replacing .pasteboard removes the standard Select All item;
                // re-add it or Cmd+A is dead in every text field.
                Button(L.t(AppLocalizationKey.locSelectAll)) {
                    NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("a", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {
                Button(L.t(AppLocalizationKey.locNewTask)) {
                    AppWindowCommandRouter(registry: appDelegate.windows, admitsScene: admitsWorkspaceMenu,
                                           admitsSharedPresentation: admitsWorkspacePrimaryPresentation)
                        .perform(.newTask, forKeyWindow: NSApp?.keyWindow)
                }
                .keyboardShortcut("n", modifiers: .command)
                NewWorkspaceWindowButton()
            }
            CommandMenu(L.t(AppLocalizationKey.locFind)) {
                Button(L.t(AppLocalizationKey.locSearchTasks)) {
                    AppWindowCommandRouter(registry: appDelegate.windows, admitsScene: admitsWorkspaceMenu,
                                           admitsSharedPresentation: admitsWorkspacePrimaryPresentation)
                        .perform(.showSearch, forKeyWindow: NSApp?.keyWindow)
                }
                .keyboardShortcut("k", modifiers: .command)
            }
            AppWindowUndoCommands(registry: appDelegate.windows, admitsScene: admitsWorkspaceMenu)
            CommandMenu(L.t("Screenshots")) {
                Button(L.t("Save screenshot")) {
                    Task { @MainActor in
                        do {
                            let info = try ScreenshotsStore.captureAndSave()
                            MyCoderAPIServer.appendLog("📸 screenshot saved: \(info.path)")
                            ChatFileOpenLogic.revealInFinder(fileURL: URL(fileURLWithPath: info.path))
                        } catch {
                            MyCoderAPIServer.appendLog("📸 screenshot failed: \(error.localizedDescription)")
                        }
                    }
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
                Divider()
                Button(L.t("Open screenshots folder")) {
                    ScreenshotsStore.reveal()
                }
            }
        }
    }

    /// - Input: the native key workspace window and its existing registered state.
    /// - Output: whether this exact scene currently matches the active backend.
    /// - What: the menu must not infer selection from shared AppState identity.
    /// - Dependencies: WorkspaceSceneActionAdmissionRegistry.
    @MainActor
    private func admitsWorkspaceMenu(_ window: NSWindow, _ state: AppState) -> Bool {
        window.isKeyWindow && state.workspaceSceneActionAdmission.allowsActiveBackend(for: window, state: state)
    }

    /// - Input: the native key workspace window and its existing state.
    /// - Output: true only for the current primary shared-modal presentation.
    /// - What: a matching secondary cannot open the hidden primary search dialog.
    /// - Dependencies: WorkspaceSceneActionAdmissionRegistry.
    @MainActor
    private func admitsWorkspacePrimaryPresentation(_ window: NSWindow, _ state: AppState) -> Bool {
        window.isKeyWindow && state.workspaceSceneActionAdmission.allowsPrimaryPresentation(for: window, state: state)
    }

    /// - Input: the captured native key window.
    /// - Output: false for any known workspace or attached sheet whose scene cannot use the backend.
    /// - What: ancestry is used only to refuse a mismatch, never to choose another paste destination.
    /// - Dependencies: exact native window registrations and passive scene admission.
    @MainActor
    private func admitsWorkspacePasteWindow(_ window: NSWindow) -> Bool {
        var current: NSWindow? = window
        var visited = Set<ObjectIdentifier>()
        while let candidate = current {
            guard visited.insert(ObjectIdentifier(candidate)).inserted else { return false }
            if let state = appDelegate.windows.state(for: candidate) {
                return state.workspaceSceneActionAdmission.allowsActiveBackend(for: candidate, state: state)
            }
            if process.hasWorkspaceAttachment(for: candidate) { return false }
            current = candidate.sheetParent ?? candidate.parent
        }
        // A native non-workspace sheet keeps the old explicit responder fallback.
        return true
    }
}

/// A stable restoration hint belongs to the window itself. The retained
/// StateObject inside WorkspaceWindowHost creates one live owner per mount.
@MainActor
struct WorkspaceScene: View {
    static let id = "workspace"
    let process: MyCoderAppProcess
    let registry: AppWindowRegistry
    @SceneStorage("com.mycoder.workspace.scope") private var restorationID: String?

    var body: some View {
        let hint = restorationID
        return WorkspaceWindowHost(registry: registry, makeState: {
            process.makeWorkspaceState(restoring: hint)
        }) { state in
            ContentView(loadInitialContent: { await process.loadWorkspaceContent(state) })
                .onAppear {
                    restorationID = state.windowPersistence.restorationID
                    process.workspaceDidAppear(state, registry: registry)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                    guard let window = note.object as? NSWindow,
                          registry.state(for: window) === state else { return }
                    process.workspaceDidBecomeKey(state)
                }
                .frame(minWidth: 900, idealWidth: 1200, maxWidth: .infinity,
                       minHeight: 600, idealHeight: 750, maxHeight: .infinity)
                .background(Color.mimo.background)
        }
    }
}

private struct NewWorkspaceWindowButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(L.t("New window")) { openWindow(id: WorkspaceScene.id) }
            .keyboardShortcut("n", modifiers: [.command, .shift])
    }
}
