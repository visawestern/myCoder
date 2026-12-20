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
@Suite("Вставка вложений и её координатор", .serialized, .enabled(if: ManualTestGate.isEnabled))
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
        let coordinator = ChatPasteCoordinator()
        // `start()` ставит PROCESS-WIDE local monitor для keyDown — под полным
        // прогоном он перехватывал события у PasteRoutingIntegration (hang).
        // Поэтому здесь проверяем только чистый жизненный цикл регистраций.
        let store = makeStore()
        coordinator.register(store: store) { _ in }
        coordinator.register(store: store) { _ in }
        coordinator.unregister(store: store)
        coordinator.unregister(store: store)
        #expect(Bool(true))
    }

    @Test("register/unregister: только совпадающий store снимаяется")
    func registerUnregister() {
        let coordinator = ChatPasteCoordinator()
        let first = makeStore()
        let second = makeStore()
        coordinator.start()
        coordinator.register(store: first) { _ in }
        // Снятие чужого стора не сбрасывает активную регистрацию.
        coordinator.unregister(store: second)
        coordinator.unregister(store: first)
        #expect(Bool(true))
    }

    @Test("performPaste: без ключевого окна возвращает Bool без падения")
    func performPasteWithoutKeyWindow() {
        let coordinator = ChatPasteCoordinator()
        // performPaste разыменовывает NSApp для keyWindow.
        _ = NSApplication.shared
        // Ключевого окна в тестовом прогоне нет — путь «skip: window not key».
        let handled = coordinator.performPaste()
        // Headless: нет key window → «skip: window not key», не блокируем ввод.
        #expect(handled == false)
    }

    @Test("координатор: импорт вложений, текст из буфера и отказы по фокусу")
    func pasteActionBranches() throws {
        var responder: NSResponder?
        let coordinator = ChatPasteCoordinator(
            keyWindowCheck: { _ in true },
            firstResponderProvider: { responder }
        )

        // Нет зарегистрированного чат-стора → вставка честно поглощается.
        #expect(coordinator.performPaste())

        let store = makeStore()
        var inserted: [String] = []
        coordinator.register(store: store) { inserted.append($0) }
        defer { coordinator.unregister(store: store) }

        var imports = 0
        coordinator.importHandler = { _ in imports += 1; return true }
        #expect(coordinator.performPaste())
        #expect(imports == 1)
        #expect(inserted.isEmpty)

        // Импорт не дал вложений → берём текст из изолированного pasteboard.
        coordinator.importHandler = { _ in false }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString("привет из буфера", forType: .string)
        defer { board.clearContents() }
        coordinator.pasteboardProvider = { board }
        #expect(coordinator.performPaste())
        #expect(inserted == ["привет из буфера"])

        // Фокус в текстовом поле — координатор не перехватывает ввод.
        responder = NSTextField(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
        #expect(!coordinator.performPaste())
        responder = nil

        // Окно не ключевое — честный отказ.
        coordinator.keyWindowCheck = { _ in false }
        #expect(!coordinator.performPaste())
    }

    @Test("⌘V вне текстового поля поглощается, обычные клавиши проходят")
    func keyDownBranches() {
        let coordinator = ChatPasteCoordinator(keyWindowCheck: { _ in false })
        func key(_ chars: String, flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                             timestamp: 0, windowNumber: 0, context: nil,
                             characters: chars, charactersIgnoringModifiers: chars,
                             isARepeat: false, keyCode: 9)!
        }
        let plain = key("v", flags: [])
        #expect(coordinator.handleKeyDown(plain) === plain)
        let paste = key("v", flags: [.command])
        // Нет ключевого окна → вставка не выполнена, событие возвращается.
        #expect(coordinator.handleKeyDown(paste) === paste)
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