import Foundation

import MyCoderCore
import MyCoderStorage
package enum AttachmentImportExecutor {
    /// Attempts clipboard import; returns true when attachments were imported.
    @discardableResult
    /// - Input: `store` — MessageAttachmentStore?
    /// - Output: Bool
    /// - What: Attempts clipboard import; returns true when attachments were imported.
    /// - Dependencies: `MessageAttachmentStore`, `ClipboardProvider`, `PasteDebugTrace.log`, `OK`
    package static func tryImportFromPasteboard(into store: MessageAttachmentStore?) -> Bool {
        guard let store else { return false }
        let result = ClipboardProvider().consume()
        guard !result.isEmpty else { return false }
        importResult(result, into: store, showErrorOnEmpty: false)
        PasteDebugTrace.log("tryImport", "OK images=\(result.images.count)", store: store)
        return true
    }

    /// Runs attachment import immediately on the main actor (AppKit paste/drop callbacks).
    /// - Input: `store` — MessageAttachmentStore?
    /// - Output: нет
    /// - What: Runs attachment import immediately on the main actor (AppKit paste/drop callbacks).
    /// - Dependencies: `MessageAttachmentStore`, `Thread.isMainThread`, `DispatchQueue.main`
    package static func importFromPasteboard(into store: MessageAttachmentStore?) {
        guard let store else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                store.importFromPasteboard()
            }
        } else {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    store.importFromPasteboard()
                }
            }
        }
    }

    /// - Input: `result` — итог вставки; `store` — куда импортировать; флаг показа ошибки.
    /// - Output: нет.
    /// - What: импортирует вложения в store, гарантируя работу на main actor.
    /// - Dependencies: `ClipboardPasteResult`, `MessageAttachmentStore`.
    package static func importResult(
        _ result: ClipboardPasteResult,
        into store: MessageAttachmentStore?,
        showErrorOnEmpty: Bool = true
    ) {
        guard let store else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                store.importResult(result, showErrorOnEmpty: showErrorOnEmpty)
            }
        } else {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    store.importResult(result, showErrorOnEmpty: showErrorOnEmpty)
                }
            }
        }
    }
}
