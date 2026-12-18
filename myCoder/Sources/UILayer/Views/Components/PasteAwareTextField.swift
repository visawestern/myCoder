import SwiftUI
import AppKit
import UniformTypeIdentifiers

private protocol AttachmentImportHandling: AnyObject {}

private extension AttachmentImportHandling where Self: NSView {
    /// - Input: нет.
    /// - Output: нет.
    /// - What: регистрирует типы drag-and-drop вложений.
    /// - Dependencies: `FileDropLogic.registeredPasteboardTypes`.
    func registerAttachmentDropTypes() {
        registerForDraggedTypes(FileDropLogic.registeredPasteboardTypes)
    }

    /// - Input: `sender`.
    /// - Output: операция drag-and-drop для вложений.
    /// - What: делегирует `FileDropLogic.dragOperation`.
    /// - Dependencies: `FileDropLogic`.
    func attachmentDragOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        FileDropLogic.dragOperation(for: sender)
    }
}

package final class AttachmentPasteTextView: NSTextView, AttachmentImportHandling {
    package var onImportFromPasteboard: (() -> Void)?
    package var onImportResult: ((ClipboardPasteResult) -> Void)?
    package var onSubmit: (() -> Void)?

    package override var acceptsFirstResponder: Bool { true }

    /// - Input: `sender`.
    /// - Output: операция вложений или стандартная.
    /// - What: при пустой операции отдаёт событие super.
    /// - Dependencies: `attachmentDragOperation`.
    package override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = attachmentDragOperation(for: sender)
        return operation == [] ? super.draggingEntered(sender) : operation
    }

    /// - Input: `sender`.
    /// - Output: операция вложений или стандартная.
    /// - What: при пустой операции отдаёт событие super.
    /// - Dependencies: `attachmentDragOperation`.
    package override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = attachmentDragOperation(for: sender)
        return operation == [] ? super.draggingUpdated(sender) : operation
    }

    /// - Input: `sender`.
    /// - Output: true, если вложения импортированы.
    /// - What: парсит drag и отдаёт результат в onImportResult или в super.
    /// - Dependencies: `FileDropLogic.parse`, `onImportResult`.
    package override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let result = FileDropLogic.parse(draggingInfo: sender)
        if !result.isEmpty {
            onImportResult?(result)
            return true
        }
        return super.performDragOperation(sender)
    }

    /// - Input: `event`.
    /// - Output: true, если обработана вставка.
    /// - What: перехватывает Cmd+V и обрабатывает вставку вложений или текста.
    /// - Dependencies: `handlePasteCommand`.
    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command),
              event.charactersIgnoringModifiers?.lowercased() == "v" else {
            return super.performKeyEquivalent(with: event)
        }
        handlePasteCommand(source: "textView-cmdV")
        return true
    }

    /// - Input: `sender`.
    /// - Output: нет.
    /// - What: сначала пробует импорт вложений, иначе стандартная вставка.
    /// - Dependencies: `handlePasteCommand`, `super.paste`.
    package override func paste(_ sender: Any?) {
        if handlePasteCommand(source: "textView-paste") {
            return
        }
        super.paste(sender)
    }

    @discardableResult
    /// - Input: источник для трейса.
    /// - Output: true, если вставка обработана.
    /// - What: импортирует вложения, иначе вставляет текст из pasteboard.
    /// - Dependencies: `tryImportAttachments`, `performPasteFromPasteboard`.
    private func handlePasteCommand(source: String) -> Bool {
        if tryImportAttachments(source: source) {
            return true
        }
        if performPasteFromPasteboard(source: "\(source)-text") {
            return true
        }
        onImportResult?(ClipboardPasteResult())
        PasteDebugTrace.log(source, "empty clipboard — showing error banner")
        return false
    }

    @discardableResult
    /// - Input: источник.
    /// - Output: true, если вставлен текст.
    /// - What: вставляет строку из pasteboard в выделение и логирует.
    /// - Dependencies: `NSPasteboard.general`, `insertText`, `PasteDebugTrace`.
    package func performPasteFromPasteboard(source: String = "textView") -> Bool {
        let pb = NSPasteboard.general
        if let string = pb.string(forType: .string), !string.isEmpty {
            insertText(string, replacementRange: selectedRange())
            PasteDebugTrace.log(source, "inserted text chars=\(string.count)")
            return true
        }
        return false
    }

    @discardableResult
    /// - Input: источник.
    /// - Output: true, если вложения были импортированы.
    /// - What: забирает clipboard-контент, логирует и отдаёт в onImportResult.
    /// - Dependencies: `ClipboardProvider`, `PasteDebugTrace`, `onImportResult`.
    private func tryImportAttachments(source: String) -> Bool {
        let result = ClipboardProvider().consume()
        PasteDebugTrace.log(
            source,
            "consume images=\(result.images.count) files=\(result.files.count) | \(PasteDebugTrace.describePasteboard())"
        )
        guard !result.isEmpty else { return false }
        if let onImportResult {
            onImportResult(result)
        } else {
            onImportFromPasteboard?()
        }
        return true
    }

    /// - Input: pasteboard и тип.
    /// - Output: true, если импортированы вложения.
    /// - What: пробует импорт, иначе стандартное чтение выделения.
    /// - Dependencies: `tryImportAttachments`, `super.readSelection`.
    package override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if tryImportAttachments(source: "textView-readSelection") {
            return true
        }
        return super.readSelection(from: pboard, type: type)
    }

    /// - Input: типы отправки и возврата.
    /// - Output: self для поддерживаемых типов или ответ super.
    /// - What: принимает image-типы pasteboard как вложения.
    /// - Dependencies: `PasteboardAttachmentDetector`.
    package override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        guard let returnType else {
            return super.validRequestor(forSendType: sendType, returnType: returnType)
        }
        if PasteboardAttachmentDetector.imagePasteboardTypes.contains(returnType) {
            return self
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    /// - Input: нет.
    /// - Output: есть ли вложения в общем pasteboard.
    /// - What: делегирует детектору.
    /// - Dependencies: `PasteboardAttachmentDetector.hasAttachments`.
    package static func pasteboardHasAttachmentsForKeyboard() -> Bool {
        PasteboardAttachmentDetector.hasAttachments()
    }
}

package final class AttachmentPasteScrollView: NSScrollView, AttachmentImportHandling {
    package var onImportFromPasteboard: (() -> Void)?
    package var onImportResult: ((ClipboardPasteResult) -> Void)?

    package override var acceptsFirstResponder: Bool { true }

    /// - Input: `sender`.
    /// - Output: операция вложений.
    /// - What: делегирует `attachmentDragOperation`.
    /// - Dependencies: `attachmentDragOperation`.
    package override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        attachmentDragOperation(for: sender)
    }

    /// - Input: `sender`.
    /// - Output: операция вложений.
    /// - What: делегирует `attachmentDragOperation`.
    /// - Dependencies: `attachmentDragOperation`.
    package override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        attachmentDragOperation(for: sender)
    }

    /// - Input: `sender`.
    /// - Output: true, если вложения импортированы.
    /// - What: парсит drag и отдаёт в onImportResult или в super.
    /// - Dependencies: `FileDropLogic.parse`, `onImportResult`.
    package override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let result = FileDropLogic.parse(draggingInfo: sender)
        if !result.isEmpty {
            onImportResult?(result)
            return true
        }
        if let textView = documentView as? AttachmentPasteTextView {
            return textView.performDragOperation(sender)
        }
        return false
    }

    /// - Input: `event`.
    /// - Output: true, если обработана Cmd+V.
    /// - What: при вставке передаёт фокус text view и импортирует вложения.
    /// - Dependencies: `AttachmentPasteTextView`, `importAttachmentsFromPasteboard`.
    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command),
              event.charactersIgnoringModifiers?.lowercased() == "v",
              let textView = documentView as? AttachmentPasteTextView else {
            return super.performKeyEquivalent(with: event)
        }
        window?.makeFirstResponder(textView)
        return textView.performKeyEquivalent(with: event)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: забирает clipboard и отдаёт вложения в onImportResult.
    /// - Dependencies: `ClipboardProvider`, `onImportResult`.
    package func importAttachmentsFromPasteboard() {
        let result = ClipboardProvider().consume()
        if !result.isEmpty {
            if let onImportResult {
                onImportResult(result)
            } else {
                onImportFromPasteboard?()
            }
            return
        }
        if let textView = documentView as? AttachmentPasteTextView {
            textView.paste(nil)
        }
    }
}

package struct PasteAwareMessageTextField: View {
    @Environment(\.interfaceFontScale) private var interfaceFontScale
    @ObservedObject package var attachmentStore: MessageAttachmentStore
    @Binding package var text: String
    package let placeholder: String
    package var onSubmit: (() -> Void)? = nil
    package var requestFocus: Bool = false
    package var focusRequest: Int = 0
    package var compact: Bool = false

    private var fieldHeight: CGFloat {
        compact
            ? InputLayout.compactTextHeight
            : InputLayout.textMaxHeight
    }

    package var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .interfaceFont(size: 14)
                    .foregroundColor(Color.mimo.textMuted)
                    .padding(.top, compact ? 8 : 2)
                    .allowsHitTesting(false)
            }

            PasteAwareTextEditor(
                text: $text,
                attachmentStore: attachmentStore,
                onSubmit: onSubmit,
                requestFocus: requestFocus,
                focusRequest: focusRequest,
                fontScale: interfaceFontScale,
                compact: compact
            )
        }
        .frame(
            maxWidth: .infinity,
            minHeight: compact ? InputLayout.compactTextHeight : InputLayout.textMinHeight,
            maxHeight: fieldHeight,
            alignment: .topLeading
        )
    }
}

private struct PasteAwareTextEditor: NSViewRepresentable {
    @Binding package var text: String
    @ObservedObject package var attachmentStore: MessageAttachmentStore
    package var onSubmit: (() -> Void)?
    package var requestFocus: Bool
    package var focusRequest: Int
    package var fontScale: CGFloat
    package var compact: Bool

    /// - Input: нет.
    /// - Output: координатор.
    /// - What: создаёт `Coordinator` с attachmentStore.
    /// - Dependencies: `Coordinator`, `attachmentStore`.
    package func makeCoordinator() -> Coordinator {
        Coordinator(attachmentStore: attachmentStore)
    }

    /// - Input: `context`.
    /// - Output: scroll view с настроенным text view.
    /// - What: конфигурирует скроллеры, регистрирует типы и создаёт attachment text view.
    /// - Dependencies: `AttachmentPasteScrollView`, `AttachmentPasteTextView`.
    package func makeNSView(context: Context) -> AttachmentPasteScrollView {
        let scrollView = AttachmentPasteScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = !compact
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.registerAttachmentDropTypes()

        let textView = AttachmentPasteTextView()
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = NSFont.systemFont(
            ofSize: InterfaceTypography.scaled(14, scale: fontScale)
        )
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 0, height: compact ? 6 : 2)
        textView.isVerticallyResizable = !compact
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: compact ? InputLayout.compactTextHeight : CGFloat.greatestFiniteMagnitude
        )
        textView.delegate = context.coordinator
        textView.string = text
        textView.onSubmit = onSubmit

        scrollView.documentView = textView
        scrollView.registerAttachmentDropTypes()
        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        context.coordinator.syncBindings(
            text: $text,
            onSubmit: onSubmit,
            textView: textView,
            scrollView: scrollView
        )
        return scrollView
    }

    /// - Input: scroll view и контекст.
    /// - Output: нет.
    /// - What: синхронизирует биндинги и обновляет text view.
    /// - Dependencies: `Coordinator.syncBindings`.
    package func updateNSView(_ scrollView: AttachmentPasteScrollView, context: Context) {
        guard let textView = scrollView.documentView as? AttachmentPasteTextView else { return }

        context.coordinator.syncBindings(
            text: $text,
            onSubmit: onSubmit,
            textView: textView,
            scrollView: scrollView
        )

        scrollView.hasVerticalScroller = !compact
        textView.isVerticallyResizable = !compact
        textView.textContainerInset = NSSize(width: 0, height: compact ? 6 : 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: compact ? InputLayout.compactTextHeight : CGFloat.greatestFiniteMagnitude
        )

        let scaledFontSize = InterfaceTypography.scaled(14, scale: fontScale)
        if textView.font?.pointSize != scaledFontSize {
            textView.font = NSFont.systemFont(ofSize: scaledFontSize)
        }

        if textView.string != text {
            textView.string = text
        }

        if focusRequest != context.coordinator.lastFocusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async {
                scrollView.window?.makeFirstResponder(textView)
            }
        } else if requestFocus && !context.coordinator.didApplyInitialFocus {
            context.coordinator.didApplyInitialFocus = true
            DispatchQueue.main.async {
                scrollView.window?.makeFirstResponder(textView)
            }
        }
    }

    package final class Coordinator: NSObject, NSTextViewDelegate {
        private var textBinding: Binding<String>?
        private let attachmentStore: MessageAttachmentStore
        package var lastFocusRequest: Int = -1
        package var didApplyInitialFocus = false
        package weak var textView: NSTextView?
        package weak var scrollView: AttachmentPasteScrollView?

        package init(attachmentStore: MessageAttachmentStore) {
            self.attachmentStore = attachmentStore
        }

        /// - Input: биндинги и вьюхи.
        /// - Output: нет.
        /// - What: сохраняет ссылки и настраивает обработчики text view.
        /// - Dependencies: `Binding`.
        package func syncBindings(
            text: Binding<String>,
            onSubmit: (() -> Void)?,
            textView: AttachmentPasteTextView,
            scrollView: AttachmentPasteScrollView
        ) {
            textBinding = text
            self.scrollView = scrollView
            textView.onSubmit = onSubmit

            let importFromPasteboard: () -> Void = { [attachmentStore] in
                AttachmentImportExecutor.importFromPasteboard(into: attachmentStore)
            }
            let importResult: (ClipboardPasteResult) -> Void = { [attachmentStore] result in
                AttachmentImportExecutor.importResult(result, into: attachmentStore)
            }
            textView.onImportFromPasteboard = importFromPasteboard
            textView.onImportResult = importResult
            scrollView.onImportFromPasteboard = importFromPasteboard
            scrollView.onImportResult = importResult
        }

        /// - Input: `notification`.
        /// - Output: нет.
        /// - What: пишет текущий текст text view в биндинг.
        /// - Dependencies: `textView`, `textBinding`.
        package func textDidChange(_ notification: Notification) {
            guard let textView, let textBinding else { return }
            textBinding.wrappedValue = textView.string
        }

        /// - Input: text view и селектор команды.
        /// - Output: true, если вставка обработана импортом вложений.
        /// - What: перехватывает paste и пробует импорт из pasteboard.
        /// - Dependencies: `AttachmentImportExecutor.tryImportFromPasteboard`.
        package func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSText.paste(_:)) else { return false }
            return AttachmentImportExecutor.tryImportFromPasteboard(into: attachmentStore)
        }
    }
}

package enum MessageInputPasteSupport {
    package static let pasteTypes: [UTType] = [.image, .fileURL, .png, .jpeg, .tiff, .heic, .pdf]

    /// - Input: биндинги изображений и файлов.
    /// - Output: нет.
    /// - What: забирает clipboard и распределяет вложения по биндингам.
    /// - Dependencies: `ClipboardProvider`.
    package static func applyPasteFromClipboard(
        images: Binding<[ClipboardImage]>,
        files: Binding<[FileInfo]>
    ) {
        let result = ClipboardProvider().consume()
        MessageAttachmentState.apply(result, images: images, files: files)
    }
}

extension MessageAttachmentStore {
    package var imagesBinding: Binding<[ClipboardImage]> {
        Binding(
            get: { self.attachedImages },
            set: { self.replaceImages($0) }
        )
    }

    package var filesBinding: Binding<[FileInfo]> {
        Binding(
            get: { self.attachedFiles },
            set: { self.replaceFiles($0) }
        )
    }
}
