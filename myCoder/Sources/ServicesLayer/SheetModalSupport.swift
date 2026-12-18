import Foundation
import Synchronization
import AppKit

import MyCoderCore
import MyCoderStorage
/// Неблокирующие sheet-презентации вместо `runModal()` (owner 2026-12-08).
///
/// `runModal()` крутит вложенный цикл на главном потоке: пока открыто окно,
/// MainActor мёртв — API-вызовы и остальные чаты стопорятся. Sheet показывает
/// то же окно без вложенного цикла; ожидание — continuation с ровно одним
/// resume (клик / таймаут / отмена).
@MainActor
package enum SheetModalSupport {

    /// - Input: подготовленный NSAlert, опциональный таймаут.
    /// - Output: ModalResponse кнопки, nil при таймауте/отмене/без окна.
    /// - What: показывает алерт sheet'ом под ключевым окном и ждёт ответ без остановки runloop.
    /// - Dependencies: `SheetResponseLatch`, AppKit sheet API.
    package static func alert(_ alert: NSAlert, timeoutSeconds: TimeInterval? = nil) async -> NSApplication.ModalResponse? {
        guard let window = hostWindow() else { return nil }
        let latch = SheetResponseLatch<NSApplication.ModalResponse>()
        return await awaitResponse(latch: latch, timeoutSeconds: timeoutSeconds,
                                   dismiss: { alert.window.close() }) { resume in
            alert.beginSheetModal(for: window) { response in resume(response) }
        }
    }

    /// - Input: подготовленная NSSavePanel/NSOpenPanel, опциональный таймаут.
    /// - Output: ModalResponse панели, nil при таймауте/отмене/без окна.
    /// - What: показывает панель sheet'ом; `panel.url` доступен после .OK как при runModal.
    /// - Dependencies: `SheetResponseLatch`, AppKit sheet API.
    package static func panel(_ panel: NSSavePanel, timeoutSeconds: TimeInterval? = nil) async -> NSApplication.ModalResponse? {
        guard let window = hostWindow() else { return nil }
        let latch = SheetResponseLatch<NSApplication.ModalResponse>()
        return await awaitResponse(latch: latch, timeoutSeconds: timeoutSeconds,
                                   dismiss: { panel.close() }) { resume in
            panel.beginSheetModal(for: window) { response in resume(response) }
        }
    }

    /// - Input: ключевое/первое видимое окно.
    /// - Output: окно-хост sheet или nil.
    /// - What: без окна sheet показать некуда — вызывающий честно получает nil вместо зависания.
    /// - Dependencies: `NSApp`.
    package static func hostWindow() -> NSWindow? {
        NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && !$0.isSheet })
    }

    /// - Input: latch, таймаут (nil — ждать без таймаута), закрытие и презентация.
    /// - Output: ответ sheet или nil.
    /// - What: гонка ровно одного resume: клик против таймаута и отмены внешнего Task.
    /// - Dependencies: `SheetResponseLatch`.
    private static func awaitResponse(
        latch: SheetResponseLatch<NSApplication.ModalResponse>,
        timeoutSeconds: TimeInterval?,
        dismiss: @escaping @MainActor () -> Void,
        present: (@escaping (NSApplication.ModalResponse) -> Void) -> Void
    ) async -> NSApplication.ModalResponse? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<NSApplication.ModalResponse?, Never>) in
                latch.install(cont)
                // Отмена могла прийти ДО установки continuation: install уже
                // резюмировал ожидание, и презентовать sheet бессмысленно —
                // он остался бы висеть без ожидающего (F-006, 2026-12-09).
                guard !latch.isFinished else { return }
                present { response in _ = latch.resume(response) }
                if let timeoutSeconds {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: UInt64(max(0, timeoutSeconds) * 1_000_000_000))
                        if latch.resume(nil) { dismiss() }
                    }
                }
            }
        } onCancel: {
            if latch.resume(nil) {
                Task { @MainActor in dismiss() }
            }
        }
    }
}

/// Ровно-один-resume latch для sheet-колбэков: клик, таймаут и отмена
/// завершают ожидание один раз; остальные попытки игнорируются.
/// Состояние под `Mutex` (книга, п. 4.2); continuation резюмится вне замка.
package final class SheetResponseLatch<T>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T?, Never>?
        var finished = false
    }

    private let state = Mutex(State())

    package init() {}

    /// - Input: continuation ожидания sheet.
    /// - Output: none.
    /// - What: сохраняет continuation; если финиш уже случился — сразу резюмит nil.
    /// - Dependencies: `Mutex`.
    package func install(_ cont: CheckedContinuation<T?, Never>) {
        let alreadyFinished = state.withLock { state -> Bool in
            if state.finished { return true }
            state.continuation = cont
            return false
        }
        if alreadyFinished { cont.resume(returning: nil) }
    }

    /// Завершено ли ожидание (клик/таймаут/отмена уже выиграли).
    ///
    /// - Input: нет.
    /// - Output: true, если resume уже произошёл (в том числе до install).
    /// - What: позволяет не презентовать sheet после ранней отмены.
    /// - Dependencies: `Mutex`.
    package var isFinished: Bool {
        state.withLock { $0.finished }
    }

    /// - Input: значение ответа (nil — таймаут/отмена).
    /// - Output: true, если этот вызов завершил ожидание.
    /// - What: атомарно завершает latch один раз; последующие вызовы — no-op.
    /// - Dependencies: `Mutex`.
    @discardableResult
    package func resume(_ value: T?) -> Bool {
        let cont = state.withLock { state -> CheckedContinuation<T?, Never>? in
            let current = state.finished ? nil : state.continuation
            state.finished = true
            state.continuation = nil
            return current
        }
        guard let cont else { return false }
        cont.resume(returning: value)
        return true
    }
}
