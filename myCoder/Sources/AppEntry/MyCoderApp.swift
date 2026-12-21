import SwiftUI
import Foundation
import AppKit
import Darwin



@main
struct MyCoderApp: App {
    @StateObject private var process = MyCoderAppProcess()
    private var appState: AppState { process.appState }
    @NSApplicationDelegateAdaptor(MyCoderAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            WorkspaceWindowHost(registry: appDelegate.windows, makeState: { appState }) { sceneState in
                ContentView()
                    .onAppear {
                        __myCoderAppState = appState
                        StuckCursorFix.install()
                        sceneState.environment.events.install(appState: sceneState)
                        MyCoderAPIServer.shared.start()
                        // Архив промптов: импорт в фоне один раз (идемпотентен);
                        // ход без импорта просто идёт без блока архива.
                        let promptArchive = sceneState.environment.promptArchive
                        DispatchQueue.global(qos: .utility).async {
                            promptArchive.preloadIfNeeded()
                        }
                        // Движок AntiBrowser НЕ стартует при запуске приложения:
                        // он поднимается только по реальной надобности — вход в
                        // веб-провайдер, веб-чат или спецпоиск (browser_fetch).
                    }
                    .frame(minWidth: 900, idealWidth: 1200, maxWidth: .infinity,
                           minHeight: 600, idealHeight: 750, maxHeight: .infinity)
                    .background(Color.mimo.background)
            }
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
                    })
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
                    AppWindowCommandRouter(registry: appDelegate.windows)
                        .perform(.newTask, forKeyWindow: NSApp?.keyWindow)
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandMenu(L.t(AppLocalizationKey.locFind)) {
                Button(L.t(AppLocalizationKey.locSearchTasks)) {
                    AppWindowCommandRouter(registry: appDelegate.windows)
                        .perform(.showSearch, forKeyWindow: NSApp?.keyWindow)
                }
                .keyboardShortcut("k", modifiers: .command)
            }
            CommandMenu(L.t(AppLocalizationKey.locActions)) {
                Button(L.t(AppLocalizationKey.locUndoLastFileChange)) {
                    AppWindowCommandRouter(registry: appDelegate.windows)
                        .perform(.undoLastFileChange, forKeyWindow: NSApp?.keyWindow)
                }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(appState.selectedSession == nil)
            }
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
}
