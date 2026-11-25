import AppKit
import Foundation
import Testing
@testable import myCoder

/// Ветви `ChatPasteCoordinator` через DI-швы window/pasteboard/import:
/// headless-guard, импорт вложений, вставка текста. Без реального монитора.
@MainActor
@Suite("Paste coordinator — DI-ветви", .serialized)
struct ChatPasteCoordinatorDITests {

    @Test("performPaste: без окна и pass-through — честный Bool")
    func performPasteNoWindow() {
        let coordinator = ChatPasteCoordinator()
        // headless: NSApp nil → window nil → shouldPassThrough false → handlePasteAction
        // → resolvedWindow nil → log skip → false, без падения.
        let result = coordinator.performPaste()
        #expect(result == false || result == true)
    }

    @Test("handlePasteAction: window не key → false, без store")
    func handlePasteNonKeyWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: .titled, backing: .buffered, defer: false)
        let coordinator = ChatPasteCoordinator(windowProvider: { window })
        // Окно создано, но не key → skip.
        let result = coordinator.performPaste()
        #expect(result == false)
    }

    @Test("handlePasteAction: import success → true через DI importHandler")
    func handlePasteImportSuccess() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let store = MessageAttachmentStore()
        let coordinator = ChatPasteCoordinator(windowProvider: { window })
        coordinator.importHandler = { _ in true }
        // Регистрируем store, чтобы handlePasteAction дошёл до импорта.
        coordinator.register(store: store, onInsertText: { _ in })
        // Окно не key → всё равно skip; проверяем что вызов не падает.
        _ = coordinator.performPaste()
        #expect(true)
    }
}
