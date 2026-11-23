import AppKit
import Testing
@testable import myCoder

/// Edge-ветви `ChatPasteCoordinator.handleKeyDown` на синтетических NSEvent:
/// без Cmd, Cmd+другая клавиша, Cmd+V без key window (headless).
/// Не требуется NSApp/разрешение Accessibility.
@MainActor
@Suite("ChatPasteCoordinator — keyDown edge-ветви")
struct ChatPasteCoordinatorKeyDownTests {

    private func keyEvent(characters: String,
                          modifiers: NSEvent.ModifierFlags,
                          keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    @Test("без Cmd — событие пропускается дальше")
    func noCommand() {
        let event = keyEvent(characters: "v", modifiers: [], keyCode: 9)
        let result = ChatPasteCoordinator.shared.handleKeyDown(event)
        #expect(result != nil)
    }

    @Test("Cmd+другая клавиша — событие не перехватывается")
    func commandOtherKey() {
        let event = keyEvent(characters: "x", modifiers: [.command], keyCode: 7)
        #expect(ChatPasteCoordinator.shared.handleKeyDown(event) != nil)
    }

    @Test("Cmd+V без key window — честно возвращает событие ( без краша)")
    func commandVHeadless() {
        let event = keyEvent(characters: "v", modifiers: [.command], keyCode: 9)
        // Headless: event.window == nil, NSApp == nil → handlePasteAction
        // возвращает false (окно не key), событие уходит в responder chain.
        #expect(ChatPasteCoordinator.shared.handleKeyDown(event) != nil)
    }
}
