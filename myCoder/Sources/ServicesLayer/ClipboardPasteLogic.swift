import Foundation
import AppKit
import SwiftUI

import MyCoderCore
import MyCoderStorage
package struct ClipboardPasteResult {
    package var images: [ClipboardImage] = []
    package var files: [FileInfo] = []

    package init(images: [ClipboardImage] = [], files: [FileInfo] = []) {
        self.images = images
        self.files = files
    }

    package var isEmpty: Bool {
        images.isEmpty && files.isEmpty
    }
}

package enum ClipboardPasteLogic {
    package static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "tif"
    ]

    /// - Input: URL.
    /// - Output: true, если расширение — изображение.
    /// - What: сравнивает lowercase-расширение с `imageExtensions`.
    /// - Dependencies: `imageExtensions`.
    package static func isImageFile(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// - Input: URL.
    /// - Output: FileInfo или nil для не-file/пустого имени.
    /// - What: собирает имя и тип файла.
    /// - Dependencies: `FileInfo`.
    package static func fileInfo(from url: URL) -> FileInfo? {
        guard url.isFileURL else { return nil }
        let name = url.lastPathComponent
        guard !name.isEmpty else { return nil }
        return FileInfo(
            name: name,
            type: FileType.from(ext: url.pathExtension),
            path: url.path
        )
    }

    /// - Input: URL файла.
    /// - Output: изображение или nil.
    /// - What: проверяет тип и читает данные с security-scoped доступом.
    /// - Dependencies: `isImageFile`, `ClipboardImage`.
    package static func imageFromFileURL(_ url: URL) -> ClipboardImage? {
        guard isImageFile(url) else { return nil }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let data = try? Data(contentsOf: url),
              let nsImage = NSImage(data: data) else {
            return nil
        }
        let clipImage = ClipboardImage.fromAppKit(nsImage: nsImage)
        return clipImage.base64.isEmpty ? nil : clipImage
    }

    /// - Input: URL-ы.
    /// - Output: изображения и файлы.
    /// - What: распределяет URL-ы по картинкам и файлам.
    /// - Dependencies: `imageFromFileURL`, `fileInfo`, `ClipboardPasteResult`.
    package static func parseFileURLs(_ urls: [URL]) -> ClipboardPasteResult {
        var result = ClipboardPasteResult()
        for url in urls {
            if let image = imageFromFileURL(url) {
                result.images.append(image)
            } else if isImageFile(url) {
                continue
            } else if let file = fileInfo(from: url) {
                result.files.append(file)
            }
        }
        return result
    }
}

package enum MessageAttachmentState {
    /// - Input: результат и накопители.
    /// - Output: нет.
    /// - What: добавляет изображения и файлы в inout-массивы.
    /// - Dependencies: `ClipboardPasteResult`.
    package static func apply(
        _ result: ClipboardPasteResult,
        images: inout [ClipboardImage],
        files: inout [FileInfo]
    ) {
        images.append(contentsOf: result.images)
        for file in result.files {
            if let path = file.path {
                guard !files.contains(where: { $0.path == path }) else { continue }
            } else {
                guard !files.contains(where: { $0.name == file.name && $0.path == nil }) else { continue }
            }
            files.append(file)
        }
    }

    /// - Input: результат и биндинги.
    /// - Output: нет.
    /// - What: добавляет вложения через биндинги SwiftUI.
    /// - Dependencies: `ClipboardPasteResult`, `Binding`.
    package static func apply(
        _ result: ClipboardPasteResult,
        images: Binding<[ClipboardImage]>,
        files: Binding<[FileInfo]>
    ) {
        guard !result.isEmpty else { return }
        var nextImages = images.wrappedValue
        var nextFiles = files.wrappedValue
        apply(result, images: &nextImages, files: &nextFiles)
        images.wrappedValue = nextImages
        files.wrappedValue = nextFiles
    }
}

package enum MessageSendValidation {
    /// - Input: текст, изображения, файлы.
    /// - Output: true, если есть непустой текст или вложения.
    /// - What: общее условие готовности отправки.
    /// - Dependencies: нет.
    package static func canSend(text: String, images: [ClipboardImage], files: [FileInfo]) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !images.isEmpty
            || !files.isEmpty
    }
}
