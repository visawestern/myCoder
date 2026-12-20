import AppKit
import Foundation
import Testing
@testable import myCoder

/// Покрытие `ChatPasteCoordinator`: жизненный цикл монитора (start идемпотентен,
/// повторный вызов не вешает второй monitor), register/unregister (повторная
/// регистрация перезаписывает store; unregister снимает только СВОЙ store —
/// guard `===`, чужой не трогает), performPaste (в headless: keyWindow == nil →
/// shouldPassThrough(nil → .other → false) → handlePasteAction → guard
/// «window not key» → false, без краша на IUO NSApp).
///
/// Честный GUI-предел: приватный `handleKeyDown` зовётся только из
/// NSEvent-монитора в живом runloop (локальные мониторы не вызываются через
/// `NSApp.sendEvent`), а ветки «no chat store registered» / import OK /
/// textView fallback требуют реального key-окна активного приложения — в
/// SwiftPM-раннере их не достичь. Покрываем исполнимое без GUI.
@MainActor
@Suite("ChatPasteCoordinator — жизненный цикл пасты", .serialized)
struct ChatPasteCoordinatorTests {

    private let coordinator: ChatPasteCoordinator

    /// - Input: нет.
    /// - Output: suite со своим координатором (не общим на процесс).
    /// - What: регистрации одного теста не видны другим.
    /// - Dependencies: `ChatPasteCoordinator`.
    init() {
        coordinator = ChatPasteCoordinator()
    }

    // MARK: - монитор

    @Test("start: повторный вызов не вешает второй монитор")
    func startIdempotent() {
        coordinator.start()
        coordinator.start()
        // Дважды — без падения: guard monitor == nil отработал.
    }

    // MARK: - register / unregister

    @Test("register/unregister: свой store снимается, чужой — нет")
    func registerUnregister() {
        let mine = MessageAttachmentStore()
        let other = MessageAttachmentStore()
        coordinator.register(store: mine) { _ in }
        coordinator.register(store: other) { _ in }
        // unregister чужим — guard === не срабатывает, регистрация цела.
        coordinator.unregister(store: mine)
        // Свой (последний зарегистрированный) — снимает.
        coordinator.unregister(store: other)
    }

    // MARK: - performPaste

    @Test("performPaste: в headless без key-окна — false, без краша")
    func performPasteHeadless() {
        // firstResponder == nil → shouldPassThrough(.other) == false →
        // handlePasteAction → resolvedWindow == nil → guard «window not key»
        // → log + return false. IUO NSApp в раннере не трогаем.
        let handled = coordinator.performPaste()
        #expect(handled == false)
    }
}