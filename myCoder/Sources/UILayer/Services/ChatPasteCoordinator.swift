import MyCoderCore
import MyCoderStorage
@preconcurrency import AppKit

package final class ChatPasteCoordinator {
    package static let shared = ChatPasteCoordinator()

    private var monitor: Any?
    private var attachmentStore: MessageAttachmentStore?
    private var onInsertText: ((String) -> Void)?

    /// DI-швы для тестов: подменяют системные окна/pasteboard и импорт
    /// вложений. Дефолт nil сохраняет прод-поведение.
    package var windowProvider: (() -> NSWindow?)? = nil
    package var pasteboardProvider: (() -> NSPasteboard)? = nil
    package var importHandler: ((MessageAttachmentStore?) -> Bool)? = nil
    /// DI-шов для headless-тестов: заменяет проверку `isKeyWindow`.
    /// Дефолт nil — реальная проверка окна в продакшене.
    package var keyWindowCheck: ((NSWindow?) -> Bool)? = nil
    /// DI-шов для headless-тестов: подменяет первого респондента окна.
    /// Дефолт nil — реальный `window.firstResponder` в продакшене.
    package var firstResponderProvider: (() -> NSResponder?)? = nil

    package init(windowProvider: (() -> NSWindow?)? = nil,
         pasteboardProvider: (() -> NSPasteboard)? = nil,
         importHandler: ((MessageAttachmentStore?) -> Bool)? = nil,
         keyWindowCheck: ((NSWindow?) -> Bool)? = nil,
         firstResponderProvider: (() -> NSResponder?)? = nil) {
        self.windowProvider = windowProvider
        self.pasteboardProvider = pasteboardProvider
        self.importHandler = importHandler
        self.keyWindowCheck = keyWindowCheck
        self.firstResponderProvider = firstResponderProvider
    }

    package func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard monitor == nil else { return }

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event) ?? event
        }

        fputs("MiMoPaste [coordinator] keyboard monitor installed\n", stderr)
    }

    package func register(store: MessageAttachmentStore, onInsertText: @escaping (String) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        MainActor.assumeIsolated {
            attachmentStore = store
            self.onInsertText = onInsertText
            if PasteDebugSettings.isEnabled {
                store.logPasteDebug("Paste monitor ready — press ⌘V or Edit → Paste")
            }
        }
        fputs("MiMoPaste [coordinator] store registered\n", stderr)
    }

    package func unregister(store: MessageAttachmentStore) {
        dispatchPrecondition(condition: .onQueue(.main))
        MainActor.assumeIsolated {
            guard attachmentStore === store else { return }
            attachmentStore = nil
            onInsertText = nil
        }
    }

    @discardableResult
    package func performPaste() -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        // Headless/CLI-контекст (SwiftPM-тесты): `NSApp` там nil — IUO уронил бы
        // процесс (performPaste → NSApp.keyWindow, найдено тестом 2026-11-21).
        let window = windowProvider?() ?? NSApp?.keyWindow
        if shouldPassThrough(firstResponder: window?.firstResponder) {
            // Let the focused control paste normally via the responder chain.
            // Headless: NSApp nil → false, а не IUO-краш (2026-11-21).
            return NSApp?.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) ?? false
        }
        return handlePasteAction(source: "menu-paste", window: window)
    }

    package func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        dispatchPrecondition(condition: .onQueue(.main))
        guard event.modifierFlags.contains(.command),
              event.charactersIgnoringModifiers?.lowercased() == "v" else {
            return event
        }

        let responder = (event.window ?? NSApp?.keyWindow)?.firstResponder
        if shouldPassThrough(firstResponder: responder) {
            return event
        }

        return handlePasteAction(source: "keyDown", window: event.window) ? nil : event
    }

    private func shouldPassThrough(firstResponder: NSResponder?) -> Bool {
        PasteRoutingDecision.shouldPassThrough(
            responder: PasteRoutingDecision.kind(of: firstResponder),
            pasteboardHasAttachments: PasteboardAttachmentDetector.hasAttachments()
        )
    }

    @discardableResult
    private func handlePasteAction(source: String, window: NSWindow?) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        let resolvedWindow = window ?? windowProvider?() ?? NSApp?.keyWindow

        guard keyWindowCheck?(resolvedWindow) ?? (resolvedWindow?.isKeyWindow == true) else {
            log(source, "skip: window not key", store: nil)
            return false
        }

        let firstResponder = firstResponderProvider?() ?? resolvedWindow?.firstResponder
        if firstResponder is NSTextField || firstResponder is NSSecureTextField {
            log(source, "skip: sidebar/search field focused", store: nil)
            return false
        }

        return MainActor.assumeIsolated { () -> Bool in
            guard let store = attachmentStore else {
                log(source, "skip: no chat store registered", store: nil)
                fputs("MiMoPaste [coordinator] ERROR: chat store not registered — open chat panel\n", stderr)
                return true
            }

            log(
                source,
                "\(PasteDebugTrace.describe(firstResponder: firstResponder)) | \(PasteDebugTrace.describePasteboard())",
                store: store
            )

            let imported = importHandler?(store)
                ?? AttachmentImportExecutor.tryImportFromPasteboard(into: store)
            if imported {
                log(source, "import OK images=\(store.attachedImages.count)", store: store)
                return true
            }

            let pasteboard = pasteboardProvider?() ?? NSPasteboard.general
            if let text = pasteboard.string(forType: .string), !text.isEmpty {
                onInsertText?(text)
                log(source, "inserted text chars=\(text.count)", store: store)
                return true
            }

            if let textView = ChatPasteWindowSearch.attachmentTextView(in: resolvedWindow) {
                resolvedWindow?.makeFirstResponder(textView)
                if textView.performPasteFromPasteboard(source: source) {
                    log(source, "textView fallback OK", store: store)
                    return true
                }
            }

            store.importResult(ClipboardPasteResult(), showErrorOnEmpty: false)
            log(source, "FAILED — \(PasteDebugTrace.describePasteboard())", store: store)
            return true
        }
    }

    private func log(_ source: String, _ message: String, store: MessageAttachmentStore?) {
        PasteDebugTrace.log(source, message, store: store)
    }
}

package final class AppDelegate: NSObject, NSApplicationDelegate {
    package func applicationDidFinishLaunching(_ notification: Notification) {
        ChatPasteCoordinator.shared.start()
    }
}
