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

    package func logPasteDebug(_ line: String) {
        lastPasteDebugLine = line
    }

    package func clearPasteDebug() {
        lastPasteDebugLine = nil
    }

    package func importFromPasteboard(using provider: ClipboardProviding = ClipboardProvider()) {
        importResult(provider.consume(), showErrorOnEmpty: true)
    }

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

    package func clear() {
        attachedImages = []
        attachedFiles = []
        lastImportError = nil
        lastPasteDebugLine = nil
        onChange?()
    }

    package func clearImportError() {
        lastImportError = nil
    }

    package func replaceImages(_ images: [ClipboardImage]) {
        attachedImages = images
        onChange?()
    }

    package func replaceFiles(_ files: [FileInfo]) {
        attachedFiles = files
        onChange?()
    }

    package func appendFile(_ file: FileInfo) {
        if let path = file.path {
            guard !attachedFiles.contains(where: { $0.path == path }) else { return }
        }
        attachedFiles.append(file)
        onChange?()
    }
}
