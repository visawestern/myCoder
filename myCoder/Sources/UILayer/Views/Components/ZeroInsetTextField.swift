import SwiftUI
import AppKit

/// AppKit text field/editor with no leading inset — SwiftUI TextField adds ~20px on macOS.
package struct ZeroInsetTextField: NSViewRepresentable {
    @Binding package var text: String
    package let placeholder: String
    package var multiline: Bool = false
    package var fontSize: CGFloat = 14
    package var focusRequest: Int = 0
    package var onSubmit: (() -> Void)?

    package init(text: Binding<String>, placeholder: String, multiline: Bool = false, fontSize: CGFloat = 14, focusRequest: Int = 0, onSubmit: (() -> Void)? = nil) {
        self._text = text
        self.placeholder = placeholder
        self.multiline = multiline
        self.fontSize = fontSize
        self.focusRequest = focusRequest
        self.onSubmit = onSubmit
    }

    /// - Input: нет.
    /// - Output: координатор с биндингом и onSubmit.
    /// - What: создаёт `Coordinator`.
    /// - Dependencies: `Coordinator`, `text`, `onSubmit`.
    package func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    /// - Input: NSView и контекст.
    /// - Output: нет.
    /// - What: при новом focusRequest на следующем тике делает responder first responder.
    /// - Dependencies: `focusRequest`, `DispatchQueue.main`.
    private func applyFocusIfRequested(to responder: NSView, context: Context) {
        guard focusRequest != context.coordinator.lastFocusRequest else { return }
        context.coordinator.lastFocusRequest = focusRequest
        DispatchQueue.main.async {
            responder.window?.makeFirstResponder(responder)
        }
    }

    /// - Input: `context`.
    /// - Output: scroll view для multiline или однострочное поле.
    /// - What: выбирает реализацию по `multiline`.
    /// - Dependencies: `makeScrollView`, `makeSingleLineField`.
    package func makeNSView(context: Context) -> NSView {
        if multiline {
            return makeScrollView(context: context)
        }
        return makeSingleLineField(context: context)
    }

    /// - Input: NSView и контекст.
    /// - Output: нет.
    /// - What: обновляет текущий binding и onSubmit перед синхронизацией поля и фокуса.
    /// - Dependencies: `syncSingleLineField`, `syncTextView`, `applyFocusIfRequested`.
    package func updateNSView(_ nsView: NSView, context: Context) {
        // A retained native editor must use its latest visit/hydration binding.
        context.coordinator.text = $text
        context.coordinator.onSubmit = onSubmit

        if multiline, let scrollView = nsView as? NSScrollView,
           let textView = scrollView.documentView as? ZeroInsetTextView {
            syncTextView(textView, context: context)
            applyFocusIfRequested(to: textView, context: context)
            return
        }

        if let field = nsView as? NSTextField {
            syncSingleLineField(field, context: context)
            applyFocusIfRequested(to: field, context: context)
        }
    }

    /// - Input: `context`.
    /// - Output: настроенное NSTextField.
    /// - What: убирает рамку/фон, ставит плейсхолдер и делегата.
    /// - Dependencies: `NSTextField`, `placeholder`.
    private func makeSingleLineField(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: fontSize)
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.translatesAutoresizingMaskIntoConstraints = false
        if let cell = field.cell as? NSTextFieldCell {
            cell.usesSingleLineMode = true
            cell.wraps = false
            cell.isScrollable = true
        }
        return field
    }

    /// - Input: `context`.
    /// - Output: scroll view с ZeroInsetTextView.
    /// - What: настраивает overlay-скроллер и текстовую вьюху без отступов.
    /// - Dependencies: `ZeroInsetTextView`, `placeholder`.
    private func makeScrollView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        // Overlay-скроллер не отнимает ширину у текста: иначе появление
        // полосы меняет перенос строк и высоту — поле дёргается.
        scrollView.scrollerStyle = .overlay
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = ZeroInsetTextView()
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = NSFont.systemFont(ofSize: fontSize)
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 0, height: 0)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.delegate = context.coordinator
        textView.string = text
        textView.onSubmit = onSubmit
        textView.placeholderString = placeholder

        scrollView.documentView = textView
        context.coordinator.textView = textView
        return scrollView
    }

    /// - Input: поле и контекст.
    /// - Output: нет.
    /// - What: обновляет текст, плейсхолдер и фокус поля.
    /// - Dependencies: `applyFocusIfRequested`.
    private func syncSingleLineField(_ field: NSTextField, context: Context) {
        if field.stringValue != text {
            field.stringValue = text
        }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        let targetSize = fontSize
        if field.font?.pointSize != targetSize {
            field.font = NSFont.systemFont(ofSize: targetSize)
        }
    }

    /// - Input: text view и контекст.
    /// - Output: нет.
    /// - What: обновляет текст, плейсхолдер и фокус текстовой вьюхи.
    /// - Dependencies: `applyFocusIfRequested`.
    private func syncTextView(_ textView: ZeroInsetTextView, context: Context) {
        if textView.string != text {
            textView.string = text
        }
        if textView.placeholderString != placeholder {
            textView.placeholderString = placeholder
        }
        textView.onSubmit = onSubmit
        let targetSize = fontSize
        if textView.font?.pointSize != targetSize {
            textView.font = NSFont.systemFont(ofSize: targetSize)
        }
    }

    package final class Coordinator: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
        package var text: Binding<String>
        package var onSubmit: (() -> Void)?
        package var lastFocusRequest: Int = 0
        fileprivate weak var textView: ZeroInsetTextView?

        package init(text: Binding<String>, onSubmit: (() -> Void)?) {
            self.text = text
            self.onSubmit = onSubmit
        }

        /// - Input: `obj`.
        /// - Output: нет.
        /// - What: пишет строку NSTextField в биндинг.
        /// - Dependencies: `text`.
        package func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        /// - Input: `notification`.
        /// - Output: нет.
        /// - What: пишет строку NSTextView в биндинг.
        /// - Dependencies: `text`.
        package func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
        }

        /// - Input: контрол, text view, селектор.
        /// - Output: true, если команда обработана.
        /// - What: Enter отправляет (кроме Shift), остальное отдаёт системе.
        /// - Dependencies: `onSubmit`.
        package func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if NSEvent.modifierFlags.contains(.shift) {
                    return false
                }
                onSubmit?()
                return true
            }
            return false
        }
    }
}

package final class ZeroInsetTextView: NSTextView {
    package var onSubmit: (() -> Void)?
    package var placeholderString: String = ""

    /// The composer must show the text-insertion (I-beam) cursor over the
    /// whole input surface. `resetCursorRects` is the standard AppKit
    /// mechanism — it beats hover-based `NSCursor.push()` hacks that race
    /// with the global `StuckCursorFix` monitor (user report 2026-10-30:
    /// the arrow stayed while hovering the message input).
    /// - Input: нет
    /// - Output: нет
    /// - What: The composer must show the text-insertion (I-beam) cursor over the whole input surface. `resetCursorRects` is the standard AppKit mechanism — it beats hover-based `NSCursor.push()` hacks that race with the global `StuckCursorFix` monitor (user report 2026-10-30: the arrow stayed while hovering the message input).
    /// - Dependencies: нет
    package override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .iBeam)
    }

    /// Native cursor delivery: SwiftUI hosting can skip cursor-rect
    /// registration for representable views, so the I-beam never took over
    /// (the global monitor then fought AppKit's arrow reset). A tracking
    /// area with `.cursorUpdate` is the designed mechanism — AppKit asks us
    /// for the cursor when the pointer enters the field, with no fighting.
    /// - Input: нет
    /// - Output: нет
    /// - What: Native cursor delivery: SwiftUI hosting can skip cursor-rect registration for representable views, so the I-beam never took over (the global monitor then fought AppKit's arrow reset). A tracking area with `.cursorUpdate` is the designed mechanism — AppKit asks us for the cursor when the pointer enters the field, with no fighting.
    /// - Dependencies: `NSTrackingArea`
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.activeInKeyWindow, .cursorUpdate, .mouseEnteredAndExited],
                owner: self,
                userInfo: nil
            )
        )
    }

    /// - Input: `event`.
    /// - Output: нет.
    /// - What: считает событие и ставит I-beam курсор.
    /// - Dependencies: `NSCursor.iBeam`, `cursorUpdateFired`.
    package override func cursorUpdate(with event: NSEvent) {
        ZeroInsetTextView.cursorUpdateFired += 1
        NSCursor.iBeam.set()
    }

    /// Diagnostic counter (exposed via `/api/debug/cursor`): how many times
    /// AppKit asked this field for its cursor (native tracking-area path).
    package static var cursorUpdateFired = 0

    /// - Input: `dirtyRect`.
    /// - Output: нет.
    /// - What: рисует плейсхолдер, если текст пуст.
    /// - Dependencies: `placeholderString`, `font`.
    package override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholderString.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 14),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let inset = textContainerInset
        let rect = NSRect(
            x: inset.width,
            y: inset.height,
            width: bounds.width - inset.width * 2,
            height: bounds.height - inset.height * 2
        )
        placeholderString.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }

    package override var string: String {
        didSet { needsDisplay = true }
    }

    /// AppKit прокручивает поле к каретке на каждом изменении текста. Когда
    /// текст целиком помещается, этот сдвиг не нужен — живой дефект
    /// 2026-12-05: поле «само прокручивалось» на 2 pt даже на двух строках.
    /// Ограничиваем прокрутку реальным диапазоном документа; при тексте выше
    /// поля прокрутка к каретке остаётся, иначе она ушла бы из вида.
    /// - Input: `range` — NSRange
    /// - Output: нет
    /// - What: AppKit прокручивает поле к каретке на каждом изменении текста. Когда текст целиком помещается, этот сдвиг не нужен — живой дефект 2026-12-05: поле «само прокручивалось» на 2 pt даже на двух строках. Ограничиваем прокрутку реальным диапазоном документа; при тексте выше поля прокрутка к каретке остаётся, иначе она ушла бы из вида.
    /// - Dependencies: `PromptFieldScrollLogic.clampedOffset`, `NSPoint`
    package override func scrollRangeToVisible(_ range: NSRange) {
        super.scrollRangeToVisible(range)
        guard let scrollView = enclosingScrollView else { return }
        let clip = scrollView.contentView
        let usedHeight = textContainer.flatMap {
            layoutManager?.usedRect(for: $0).height
        } ?? 0
        let target = PromptFieldScrollLogic.clampedOffset(
            proposed: clip.bounds.origin.y,
            documentHeight: max(frame.height, usedHeight),
            clipHeight: clip.bounds.height
        )
        guard abs(clip.bounds.origin.y - target) > 0.01 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: target))
        scrollView.reflectScrolledClipView(clip)
    }

    /// - Input: `event`.
    /// - Output: нет.
    /// - What: Enter без Shift и без marked text отправляет сообщение, иначе стандартная обработка.
    /// - Dependencies: `hasMarkedText`, `onSubmit`.
    package override func keyDown(with event: NSEvent) {
        // P13 (ревью 2026-12-13): при наборе через метод ввода (японский,
        // китайский, корейский) Enter подтверждает набранное слово, а не
        // отправляет сообщение с недописанным текстом.
        if event.keyCode == 36, !event.modifierFlags.contains(.shift), !hasMarkedText() {
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }
}
