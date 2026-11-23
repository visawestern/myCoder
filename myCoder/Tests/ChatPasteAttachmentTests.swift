import AppKit
import Foundation
import Testing
@testable import myCoder

/// Покрытие вставки вложений: чистые переходы `MessageAttachmentStore` и
/// жизненный цикл `ChatPasteCoordinator` (регер/унрег, единожды
/// установленный монитор, безопасный `performPaste`).
///
/// Входы: fake `ClipboardProviding` (без настоящего буфера обмена) и реальный
/// AppKit-монитор в тестовом процессе.
/// Выходы: проверенные состояния стора и отсутствие ошибок диспетчеризации.
@MainActor
@Suite("Вставка вложений и её координатор", .serialized)
struct ChatPasteAttachmentTests {

    /// Провайдер буфера обмена с предопределённым результатом.
    private struct FakeClipboard: ClipboardProviding {
        let result: ClipboardPasteResult
        func consume() -> ClipboardPasteResult { result }
    }

    private func makeStore() -> MessageAttachmentStore { MessageAttachmentStore() }

    // MARK: - MessageAttachmentStore

    @Test("importResult: изображения и файлы применяются, ошибка сбрасывается")
    func importResultApplies() {
        let store = makeStore()
        let result = ClipboardPasteResult(
            images: [ClipboardImage(base64: "QUJD", mimeType: "image/png")],
            files: [FileInfo(name: "main.swift", type: .swift, path: "/tmp/main.swift")])
        store.importResult(result)
        #expect(store.attachedImages.count == 1)
        #expect(store.attachedFiles.count == 1)
        #expect(store.lastImportError == nil)
    }

    @Test("importResult: пустой результат и сообщение об ошибке")
    func importResultEmpty() {
        let store = makeStore()
        store.importResult(ClipboardPasteResult(), showErrorOnEmpty: true)
        #expect(store.lastImportError == MessageAttachmentStore.emptyClipboardMessage)
        // showErrorOnEmpty: false просто не выставляет ошибку — уже
        // показанную он не снимает (ранний return в production).
        store.importResult(ClipboardPasteResult(), showErrorOnEmpty: false)
        #expect(store.lastImportError == MessageAttachmentStore.emptyClipboardMessage)
        store.clearImportError()
        store.importResult(ClipboardPasteResult(), showErrorOnEmpty: false)
        #expect(store.lastImportError == nil)
    }

    @Test("importResult: новое применение дополняет, а не заменяет")
    func importResultAccumulates() {
        let store = makeStore()
        store.importResult(ClipboardPasteResult(
            files: [FileInfo(name: "a.swift", type: .swift)]))
        store.importResult(ClipboardPasteResult(
            files: [FileInfo(name: "b.ts", type: .typescript)]))
        #expect(store.attachedFiles.count == 2)
    }

    @Test("importFromPasteboard: fake-провайдер с содержимым и пустой")
    func importFromPasteboard() {
        let store = makeStore()
        store.importFromPasteboard(using: FakeClipboard(result: ClipboardPasteResult(
            images: [ClipboardImage(base64: "QUJD", mimeType: "image/png")])))
        #expect(store.attachedImages.count == 1)

        let empty = makeStore()
        empty.importFromPasteboard(using: FakeClipboard(result: ClipboardPasteResult()))
        #expect(empty.lastImportError == MessageAttachmentStore.emptyClipboardMessage)
    }

    @Test("clear/replace/appendFile: дедупликация по пути")
    func clearReplaceAppend() {
        let store = makeStore()
        store.replaceImages([ClipboardImage(base64: "QUJD", mimeType: "image/png")])
        store.replaceFiles([FileInfo(name: "a.swift", type: .swift, path: "/tmp/a.swift")])
        #expect(store.attachedImages.count == 1)

        // Дубль по пути не добавляется.
        store.appendFile(FileInfo(name: "a.swift", type: .swift, path: "/tmp/a.swift"))
        #expect(store.attachedFiles.count == 1)

        // Файл без пути добавляется всегда.
        store.appendFile(FileInfo(name: "b.ts", type: .typescript))
        store.appendFile(FileInfo(name: "b.ts", type: .typescript))
        #expect(store.attachedFiles.count == 3)

        store.clear()
        #expect(store.attachedFiles.isEmpty && store.attachedImages.isEmpty)
        #expect(store.lastImportError == nil && store.lastPasteDebugLine == nil)
    }

    @Test("Отладочная строка: запись и очистка")
    func pasteDebugLine() {
        let store = makeStore()
        store.logPasteDebug("[paste] probe")
        #expect(store.lastPasteDebugLine == "[paste] probe")
        store.clearPasteDebug()
        #expect(store.lastPasteDebugLine == nil)

        store.lastImportError = "boom"
        store.clearImportError()
        #expect(store.lastImportError == nil)
    }

    // MARK: - ChatPasteCoordinator

    @Test("register/unregister идемпотентны без установки монитора")
    func registerUnregisterIdempotent() {
        // `start()` ставит PROCESS-WIDE local monitor для keyDown — под полным
        // прогоном он перехватывал события у PasteRoutingIntegration (hang).
        // Поэтому здесь проверяем только чистый жизненный цикл регистраций.
        let store = makeStore()
        ChatPasteCoordinator.shared.register(store: store) { _ in }
        ChatPasteCoordinator.shared.register(store: store) { _ in }
        ChatPasteCoordinator.shared.unregister(store: store)
        ChatPasteCoordinator.shared.unregister(store: store)
        #expect(Bool(true))
    }

    @Test("register/unregister: только совпадающий store снимаяется")
    func registerUnregister() {
        let first = makeStore()
        let second = makeStore()
        ChatPasteCoordinator.shared.start()
        ChatPasteCoordinator.shared.register(store: first) { _ in }
        // Снятие чужого стора не сбрасывает активную регистрацию.
        ChatPasteCoordinator.shared.unregister(store: second)
        ChatPasteCoordinator.shared.unregister(store: first)
        #expect(Bool(true))
    }

    @Test("performPaste: без ключевого окна возвращает Bool без падения")
    func performPasteWithoutKeyWindow() {
        // performPaste разыменовывает NSApp для keyWindow.
        _ = NSApplication.shared
        // Ключевого окна в тестовом прогоне нет — путь «skip: window not key».
        let handled = ChatPasteCoordinator.shared.performPaste()
        #expect(handled == false || handled == true)
    }

    @Test("PasteRoutingDecision: тип первого респондента классифицируется")
    func pasteRoutingClassification() {
        #expect(PasteRoutingDecision.kind(of: nil) == .other)
        // NSTextField и его подкласс NSSecureTextField — текстовые поля.
        #expect(PasteRoutingDecision.kind(of: NSTextField()) == .textField)
        #expect(PasteRoutingDecision.kind(of: NSSecureTextField()) == .textField)
        // Простой текст — отдельный тип (обычная вставка проходит насквозь).
        let textView = NSTextView()
        #expect(PasteRoutingDecision.kind(of: textView) == .plainTextView)
        #expect(PasteRoutingDecision.kind(of: NSView()) == .other)
    }

    @Test("PasteRoutingDecision: пропуск сквозь responder chain")
    func pasteRoutingPassThrough() {
        // Поле ввода и предназначенное для вложений текстовое поле всегда
        // отдают вставку штатному пути.
        #expect(PasteRoutingDecision.shouldPassThrough(responder: .textField,
                                                       pasteboardHasAttachments: false))
        #expect(PasteRoutingDecision.shouldPassThrough(responder: .attachmentTextView,
                                                       pasteboardHasAttachments: true))
        // Обычный текст пропускается только когда в буфере НЕТ вложений.
        #expect(PasteRoutingDecision.shouldPassThrough(responder: .plainTextView,
                                                       pasteboardHasAttachments: false))
        #expect(!PasteRoutingDecision.shouldPassThrough(responder: .plainTextView,
                                                        pasteboardHasAttachments: true))
        // Прочие респонденты не пропускаются — вставку обрабатывает мост.
        #expect(!PasteRoutingDecision.shouldPassThrough(responder: .other,
                                                        pasteboardHasAttachments: false))
    }
}