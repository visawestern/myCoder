import SwiftUI
import AppKit
import Quartz

package final class PathClickTextView: NSTextView, NSTextViewDelegate {
    package weak var menuCoordinator: FileOpenMenuCoordinator?
    var browserFileMenuEpoch = BrowserFileMenuSourceEpoch()
    var browserFileMenuOrigin: (@MainActor (NSWindow, PassiveTextPoolRowReceipt?) -> BrowserFileMenuAction?)?
    #if DEBUG
    private static let reportsOpening = ProcessInfo.processInfo.environment["MYCODER_QA_OPENING_METRICS"] == "1"
    #endif
    package weak var proseTiming: PassiveVisibleProseOpeningTiming?
    package var proseTimingTicket: PassiveVisibleProseOpeningTiming.RowTicket?

    /// - Input: actual native dirty rect.
    /// - Output: original AppKit draw and optional one-shot sample.
    /// - What: no timing work on ordinary repeat draws after the ticket settles.
    /// - Dependencies: AppKit draw and exact scene-owned prose timing.
    package override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ticket = proseTimingTicket, let timing = proseTiming else { return }
        guard timing.accepts(ticket) else {
            clearProseTiming()
            return
        }
        if PassiveVisibleProseDraw.containsVisibleGlyph(self, dirtyRect: dirtyRect) {
            let accepted = timing.recordVisibleProse(ticket)
            #if DEBUG
            if accepted, Self.reportsOpening, let document = enclosingScrollView?.documentView {
                var ids = Set<String>()
                var stack = [document]
                while let item = stack.popLast() {
                    if let text = item as? PathClickTextView, let row = text.renderPoolRowReceipt,
                       row.display == ticket.display, text.window === window { ids.insert(row.messageID) }
                    stack.append(contentsOf: item.subviews)
                }
                let stats = timing.snapshot()
                let sample = "[open] n=\(stats.attempts) mounted=\(ids.count) time=\(stats.lastSuccessfulElapsed ?? .zero)\n"
                FileHandle.standardError.write(Data(sample.utf8))
            }
            #endif
            clearProseTiming()
        }
    }
    /// Ключ пула рендера (профиль attributed-строки): нужен, чтобы вернуть
    /// view в `RenderedTextViewPool` из статического `dismantleNSView`.
    package var renderPoolKey: MarkdownAttributedStringBuilder.RenderKey?
    /// Пул окна, из которого view выдан (или в который вернётся).
    package weak var renderPool: RenderedTextViewPool?
    /// Passive ownership captured when this view was mounted; it is not a
    /// chat/session identity or a routing destination.
    package var renderPoolOwnerID: UUID?
    /// Original mount's return authorization, retained weakly with respect to
    /// the scene lease. A native view cannot prolong its scene's lifetime.
    package var renderPoolReturnAuthorization: PassiveTextPoolSceneReturnAuthorization?
    /// Optional provenance of the current mounted passive row. The pool
    /// captures its value at detach; it is not a visibility or release signal.
    package var renderPoolRowReceipt: PassiveTextPoolRowReceipt?
    /// Последняя установленная строка (экземпляр из кэша рендера): по ней
    /// `updateNSView` без копирования понимает, что менять нечего.
    package var renderedAttributed: NSAttributedString?
    private var mouseDownLocation: NSPoint = .zero

    /// - Input: `event`.
    /// - Output: нет.
    /// - What: запоминает точку и показывает меню вместо системного открытия ссылки.
    /// - Dependencies: `NSEvent`, `convert(_:from:)`.
    package override func mouseDown(with event: NSEvent) {
        mouseDownLocation = convert(event.locationInWindow, from: nil)
        // По пути: super.mouseDown активирует .link сразу на нажатии —
        // системный диалог открытия mycoder-file поверх нашего меню
        // (owner report 2026-12-07). Меню показываем на нажатии (как
        // контекстное): показ на mouseUp гасился тем же событием.
        if let path = filePath(at: mouseDownLocation) {
            presentOpenWithMenu(for: path, at: event)
            return
        }
        super.mouseDown(with: event)
    }

    /// Делегат: клик по ссылке-пути обработан нами (меню), системное
    /// открытие URL не выполняем. Подстраховка к mouseDown выше; заодно
    /// покрывает AX-активацию ссылки (VoiceOver/автоматизация).
    /// - Input: `textView` — NSTextView, `link` — Any, `charIndex` — Int
    /// - Output: Bool
    /// - What: Делегат: клик по ссылке-пути обработан нами (меню), системное открытие URL не выполняем. Подстраховка к mouseDown выше; заодно покрывает AX-активацию ссылки (VoiceOver/автоматизация).
    /// - Dependencies: `NSTextView`, `MyCoderAPIServer.appendLog`, `NSRect`
    package func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let storage = textStorage, storage.length > 0,
              charIndex >= 0, charIndex < storage.length,
              let path = storage.attribute(.chatFilePath, at: charIndex, effectiveRange: nil) as? String
        else {
            MyCoderAPIServer.appendLog("🧭 clickedOnLink: no chatFilePath at \(charIndex)")
            return false
        }
        MyCoderAPIServer.appendLog("🧭 clickedOnLink: path=\(path) idx=\(charIndex)")
        if let layoutManager, let container = textContainer {
            let glyphRect = layoutManager.boundingRect(
                forGlyphRange: NSRange(location: charIndex, length: 1), in: container)
            var viewPoint = glyphRect.origin
            viewPoint.x += textContainerOrigin.x
            viewPoint.y += textContainerOrigin.y
            let windowPoint = convert(viewPoint, to: nil)
            if let window {
                let screen = window.convertToScreen(
                    NSRect(origin: windowPoint, size: .zero)).origin
                presentOwnedFileMenu(for: path, at: screen, from: window)
            }
        }
        return true
    }

    /// S11: Quick Look ищет контроллер по цепочке респондеров. Поле
    /// ответа — первый респондер, и без этого оно подсовывало панели свою
    /// ссылку `mycoder-file:` вместо файла из меню.
    /// - Input: панель Quick Look.
    /// - Output: true, если в меню пути выбран файл для предпросмотра.
    /// - What: управление панелью берёт поле, но отдаёт координатору.
    /// - Dependencies: `FileOpenMenuCoordinator.hasPreviewItem`.
    package override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        menuCoordinator?.hasPreviewItem == true
    }

    /// - Input: панель Quick Look.
    /// - Output: нет.
    /// - What: источник данных — файл, выбранный в меню пути.
    /// - Dependencies: `FileOpenMenuCoordinator.attachPreviewPanel`.
    package override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard let panel else { return }
        menuCoordinator?.attachPreviewPanel(panel)
    }

    /// - Input: панель Quick Look.
    /// - Output: нет.
    /// - What: панель закрыта — ничего не держим.
    /// - Dependencies: нет.
    package override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}

    /// - Input: `event`.
    /// - Output: нет.
    /// - What: обрабатывает одиночный клик, остальные отдаёт super.
    /// - Dependencies: `NSEvent`.
    package override func mouseUp(with event: NSEvent) {
        guard event.clickCount == 1 else {
            super.mouseUp(with: event)
            return
        }
        let upLocation = convert(event.locationInWindow, from: nil)
        // Меню уже показано на mouseDown; здесь только глотаем событие,
        // чтобы super не активировал .link и не гасил меню.
        if filePath(at: upLocation) != nil { return }
        super.mouseUp(with: event)
    }

    /// Правый клик по пути показывает то же меню «Открыть с помощью / Finder».
    /// - Input: `event` — NSEvent
    /// - Output: нет
    /// - What: Правый клик по пути показывает то же меню «Открыть с помощью / Finder».
    /// - Dependencies: `NSEvent`
    package override func rightMouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let path = filePath(at: point) {
            presentOpenWithMenu(for: path, at: event)
            return
        }
        super.rightMouseUp(with: event)
    }

    /// - Input: `point`.
    /// - Output: путь файла под курсором или nil.
    /// - What: ищет индекс символа и атрибут `.chatFilePath`.
    /// - Dependencies: `layoutManager`, `textContainer`.
    private func filePath(at point: NSPoint) -> String? {
        guard let layoutManager, let container = textContainer else { return nil }
        let index = layoutManager.characterIndex(
            for: point,
            in: container,
            fractionOfDistanceBetweenInsertionPoints: nil
        )
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let clamped = min(index, storage.length - 1)
        // Прямой путь: атрибут `.chatFilePath`. Запасной вариант — ссылка
        // своей схемы `mycoder-file` (если атрибут по какой-то причине не
        // доехал, но ссылка есть).
        if let path = storage.attribute(.chatFilePath, at: clamped, effectiveRange: nil) as? String {
            return path
        }
        let link = storage.attribute(.link, at: clamped, effectiveRange: nil)
        return ChatFileLinkLogic.path(fromLink: link)
    }

    /// Курсор: текстовый (I-beam) на всём тексте, палец поверх кликабельных
    /// токенов (пути `.chatFilePath` и любые ссылки `.link`). Стандартный
    /// вызов `super` не используется: порядок его внутренних rect'ов не
    /// гарантирован, и он может перебивать «палец» текстовым курсором —
    /// отсюда мерцание. Здесь явно: сначала I-beam на весь `bounds`, затем
    /// поверх — рука на ссылках. Rect'ы руки расширяются на 1.5 pt, чтобы не
    /// было зазоров между глифами.
    /// - Input: нет
    /// - Output: нет
    /// - What: Курсор: текстовый (I-beam) на всём тексте, палец поверх кликабельных токенов (пути `.chatFilePath` и любые ссылки `.link`). Стандартный вызов `super` не используется: порядок его внутренних rect'ов не гарантирован, и он может перебивать «палец» текстовым курсором — отсюда мерцание. Здесь явно: сначала I-beam на весь `bounds`, затем поверх — рука на ссылках. Rect'ы руки расширяются на 1.5 pt, чтобы не было зазоров между глифами.
    /// - Dependencies: нет
    package override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
        guard let storage = textStorage, storage.length > 0 else { return }
        storage.enumerateAttribute(.chatFilePath, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value as? String != nil else { return }
            self.addPointingHandRects(for: range)
        }
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            self.addPointingHandRects(for: range)
        }
    }

    /// True, когда точка (в координатах окна) находится над кликабельным
    /// токеном — путём или ссылкой. Используется `StuckCursorFix`, чтобы НЕ
    /// перебивать «палец» текстовым курсором: cursor rect уже поставил руку.
    ///
    /// Вход: точка в координатах окна.
    /// Выход: true над путём/ссылкой.
    /// Зависимости: `filePath(at:)`, TextKit.
    package func canShowPointingHand(at pointInWindow: NSPoint) -> Bool {
        let local = convert(pointInWindow, from: nil)
        if filePath(at: local) != nil { return true }
        guard let layoutManager, let container = textContainer else { return false }
        let index = layoutManager.characterIndex(
            for: local,
            in: container,
            fractionOfDistanceBetweenInsertionPoints: nil
        )
        guard let storage = textStorage, storage.length > 0 else { return false }
        let clamped = min(index, storage.length - 1)
        return storage.attribute(.link, at: clamped, effectiveRange: nil) != nil
    }

    /// Добавить cursor-прямоугольники «пальца» для диапазона символов.
    ///
    /// Вход: `range` — диапазон кликабельного пути.
    /// Выход: нет (side effect: `addCursorRect`).
    /// Зависимости: `layoutManager`, `textContainer`, `CursorRectGeometry`.
    /// - Input: `range` — NSRange
    /// - Output: нет
    /// - What: Добавить cursor-прямоугольники «пальца» для диапазона символов.
    /// - Dependencies: `NSNotFound`, `CursorRectGeometry.expanded`
    private func addPointingHandRects(for range: NSRange) {
        guard let layoutManager, let container = textContainer else { return }
        layoutManager.enumerateEnclosingRects(
            forGlyphRange: range,
            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
            in: container
        ) { rect, _ in
            self.addCursorRect(
                CursorRectGeometry.expanded(rect, by: 1.5, within: self.bounds),
                cursor: .pointingHand
            )
        }
    }
}
