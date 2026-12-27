import Foundation
import SwiftUI

import MyCoderCore
import MyCoderStorage
@MainActor
package final class MessageAttachmentStore: ObservableObject {

    package init() {}
    @Published package private(set) var attachedImages: [ClipboardImage] = []
    @Published package private(set) var attachedFiles: [FileInfo] = []
    @Published package var lastImportError: String?
    @Published package private(set) var lastPasteDebugLine: String?

    /// Немедленное уведомление об изменении вложений: владелец стора ставит
    /// сюда сохранение черновика чата, чтобы картинка/файл не терялись при
    /// аварии до отправки. Ставится композером; nil — поведение как раньше.
    package var onChange: (() -> Void)?

    package static let emptyClipboardMessage = "No image or file in clipboard."

    /// - Input: `line`.
    /// - Output: нет.
    /// - What: запоминает последнюю отладочную строку вставки.
    /// - Dependencies: `lastPasteDebugLine`.
    package func logPasteDebug(_ line: String) {
        lastPasteDebugLine = line
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: обнуляет отладочную строку.
    /// - Dependencies: `lastPasteDebugLine`.
    package func clearPasteDebug() {
        lastPasteDebugLine = nil
    }

    /// - Input: провайдер буфера обмена.
    /// - Output: нет.
    /// - What: читает вставку и импортирует с показом ошибки при пустом.
    /// - Dependencies: `ClipboardProviding`, `importResult`.
    package func importFromPasteboard(using provider: ClipboardProviding = ClipboardProvider()) {
        importResult(provider.consume(), showErrorOnEmpty: true)
    }

    /// - Input: результат вставки и флаг ошибки.
    /// - Output: нет.
    /// - What: при пустом ставит ошибку (если нужно), иначе добавляет вложения.
    /// - Dependencies: `ClipboardPasteResult`, `emptyClipboardMessage`.
    package func importResult(_ result: ClipboardPasteResult, showErrorOnEmpty: Bool = true) {
        guard !result.isEmpty else {
            if showErrorOnEmpty {
                lastImportError = Self.emptyClipboardMessage
            }
            return
        }

        lastImportError = nil
        var images = attachedImages
        var files = attachedFiles
        MessageAttachmentState.apply(result, images: &images, files: &files)
        attachedImages = images
        attachedFiles = files
        onChange?()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает вложения, ошибку и отладочную строку.
    /// - Dependencies: `attachedImages`, `attachedFiles`, `lastImportError`, `lastPasteDebugLine`.
    package func clear() {
        attachedImages = []
        attachedFiles = []
        lastImportError = nil
        lastPasteDebugLine = nil
        onChange?()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: обнуляет ошибку импорта.
    /// - Dependencies: `lastImportError`.
    package func clearImportError() {
        lastImportError = nil
    }

    /// - Input: изображения.
    /// - Output: нет.
    /// - What: заменяет список и уведомляет onChange.
    /// - Dependencies: `attachedImages`, `onChange`.
    package func replaceImages(_ images: [ClipboardImage]) {
        attachedImages = images
        onChange?()
    }

    /// - Input: файлы.
    /// - Output: нет.
    /// - What: заменяет список и уведомляет onChange.
    /// - Dependencies: `attachedFiles`, `onChange`.
    package func replaceFiles(_ files: [FileInfo]) {
        attachedFiles = files
        onChange?()
    }

    /// - Input: images and files from the selected chat's draft (empty for a new owner).
    /// - Output: none; updates only attachment lists that are or were nonempty.
    /// - What: avoids publishing empty-to-empty replacements on draft restore.
    /// - Dependencies: `replaceImages`, `replaceFiles`; ordinary composer edits are unchanged.
    package func restoreDraftAttachments(images: [ClipboardImage], files: [FileInfo]) {
        if !attachedImages.isEmpty || !images.isEmpty {
            replaceImages(images)
        }
        if !attachedFiles.isEmpty || !files.isEmpty {
            replaceFiles(files)
        }
    }

    /// - Input: файл.
    /// - Output: нет.
    /// - What: добавляет файл без дубля по пути и уведомляет onChange.
    /// - Dependencies: `attachedFiles`, `onChange`.
    package func appendFile(_ file: FileInfo) {
        if let path = file.path {
            guard !attachedFiles.contains(where: { $0.path == path }) else { return }
        }
        attachedFiles.append(file)
        onChange?()
    }
}
