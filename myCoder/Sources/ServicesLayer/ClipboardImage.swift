import AppKit

import MyCoderCore
import MyCoderStorage
package protocol ClipboardProviding {
    /// - Input: нет.
    /// - Output: изображения и файлы из буфера.
    /// - What: контракт чтения вложений из pasteboard.
    /// - Dependencies: `ClipboardPasteResult`.
    func consume() -> ClipboardPasteResult
}

extension ClipboardProvider: ClipboardProviding {}

package enum PasteboardIsolation {
    private static let lock = NSRecursiveLock()

    /// - Input: `work` — критическая секция.
    /// - Output: результат work.
    /// - What: выполняет под глобальным lock, чтобы вставки не пересекались.
    /// - Dependencies: `lock`.
    package static func withExclusiveAccess<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }
}

package class ClipboardProvider {

    package init() {}
    /// - Input: нет.
    /// - Output: изображение из буфера или nil.
    /// - What: читает pasteboard под эксклюзивным доступом.
    /// - Dependencies: `PasteboardIsolation`, `fetchImageUnsynchronized`.
    package func fetchImage() -> NSImage? {
        PasteboardIsolation.withExclusiveAccess {
            fetchImageUnsynchronized()
        }
    }

    /// - Input: pasteboard.
    /// - Output: вложения из него.
    /// - What: читает под эксклюзивным доступом.
    /// - Dependencies: `PasteboardIsolation`, `consumeUnsynchronized`.
    package func consume(on pasteboard: NSPasteboard = .general) -> ClipboardPasteResult {
        PasteboardIsolation.withExclusiveAccess {
            consumeUnsynchronized(from: pasteboard)
        }
    }

    /// - Input: нет.
    /// - Output: вложения из общего pasteboard.
    /// - What: делегирует `consume(on:)`.
    /// - Dependencies: `consume(on:)`.
    package func consume() -> ClipboardPasteResult {
        consume(on: .general)
    }

    /// - Input: нет.
    /// - Output: изображение из общего pasteboard или nil.
    /// - What: пробует NSImage(pasteboard:) и другие типы; вызывать под lock.
    /// - Dependencies: `NSPasteboard.general`, `NSImage`.
    private func fetchImageUnsynchronized() -> NSImage? {
        let pb = NSPasteboard.general

        if let image = NSImage(pasteboard: pb) {
            return image
        }

        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let image = images.first {
            return image
        }

        for type in imageTypes {
            if let data = pb.data(forType: type), let image = NSImage(data: data) {
                return image
            }
        }

        return nil
    }

    /// - Input: pasteboard.
    /// - Output: вложения.
    /// - What: пробует items, raw data, файлы и логгирует пустой результат; вызывать под lock.
    /// - Dependencies: `consumeImageFromPasteboardItems`, `consumeRawImageData`, `consumeNonImageFileURLs`, `consumeImageFileURLs`, `logEmptyConsume`.
    private func consumeUnsynchronized(from pb: NSPasteboard) -> ClipboardPasteResult {
        if let itemResult = consumeImageFromPasteboardItems(pb) {
            return itemResult
        }

        if let rawResult = consumeRawImageData(from: pb) {
            return rawResult
        }

        if let image = NSImage(pasteboard: pb), let clipImage = ClipboardImage.from(nsImage: image) {
            return ClipboardPasteResult(images: [clipImage])
        }

        // Materializes promised screenshot pasteboard items (Ctrl+Shift+Cmd+3 / screencapture).
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let image = images.first,
           let clipImage = ClipboardImage.from(nsImage: image) {
            return ClipboardPasteResult(images: [clipImage])
        }

        if let imageFileResult = consumeImageFileURLs(from: pb) {
            return imageFileResult
        }

        if let scanned = consumeByScanningAllItemTypes(from: pb) {
            return scanned
        }

        if let nonImageFiles = consumeNonImageFileURLs(from: pb) {
            return nonImageFiles
        }

        #if DEBUG
        logEmptyConsume(from: pb)
        #endif

        return ClipboardPasteResult()
    }

    #if DEBUG
    /// - Input: pasteboard.
    /// - Output: нет.
    /// - What: пишет в лог типы содержимого при пустой вставке.
    /// - Dependencies: `AppLog.append`.
    private func logEmptyConsume(from pb: NSPasteboard) {
        let types = pb.types?.map(\.rawValue).joined(separator: ", ") ?? "none"
       AppLog.append("[ClipboardProvider] empty consume; pasteboard types: \(types)")
    }
    #endif

    /// - Input: pasteboard.
    /// - Output: file-URL-ы из элементов.
    /// - What: читает `.fileURL`/`.URL` и оставляет только file-схему.
    /// - Dependencies: Foundation.
    private func fileURLs(from pb: NSPasteboard) -> [URL] {
        var urls: [URL] = []
        if let items = pb.pasteboardItems {
            for item in items {
                if let urlString = item.string(forType: .fileURL) ?? item.string(forType: .URL),
                   let url = URL(string: urlString), url.isFileURL {
                    urls.append(url)
                }
            }
        }
        let objectURLs = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
        for url in objectURLs where url.isFileURL && !urls.contains(url) {
            urls.append(url)
        }
        return urls
    }

    /// - Input: pasteboard.
    /// - Output: результат с не-картинками или nil.
    /// - What: собирает FileInfo для не-изображений.
    /// - Dependencies: `fileURLs`, `ClipboardPasteLogic.isImageFile`.
    private func consumeNonImageFileURLs(from pb: NSPasteboard) -> ClipboardPasteResult? {
        let urls = fileURLs(from: pb)
        guard !urls.isEmpty else { return nil }

        var files: [FileInfo] = []
        for url in urls where !ClipboardPasteLogic.isImageFile(url) {
            if let file = ClipboardPasteLogic.fileInfo(from: url) {
                files.append(file)
            }
        }
        return files.isEmpty ? nil : ClipboardPasteResult(files: files)
    }

    /// - Input: pasteboard.
    /// - Output: результат по картинкам-файлам или nil.
    /// - What: фильтрует image-файлы и парсит их.
    /// - Dependencies: `fileURLs`, `ClipboardPasteLogic`.
    private func consumeImageFileURLs(from pb: NSPasteboard) -> ClipboardPasteResult? {
        let urls = fileURLs(from: pb).filter { ClipboardPasteLogic.isImageFile($0) }
        guard !urls.isEmpty else { return nil }
        let fileResult = ClipboardPasteLogic.parseFileURLs(urls)
        return fileResult.isEmpty ? nil : fileResult
    }

    /// - Input: pasteboard.
    /// - Output: результат с изображениями или nil.
    /// - What: перебирает элементы и пары rawImageTypePairs.
    /// - Dependencies: `rawImageTypePairs`, `ClipboardImage.from`.
    private func consumeImageFromPasteboardItems(_ pb: NSPasteboard) -> ClipboardPasteResult? {
        guard let items = pb.pasteboardItems, !items.isEmpty else { return nil }

        for item in items {
            for (type, mimeType) in rawImageTypePairs {
                guard let data = item.data(forType: type),
                      let clipImage = ClipboardImage.from(imageData: data, mimeType: mimeType) else {
                    continue
                }
                return ClipboardPasteResult(images: [clipImage])
            }
        }

        return nil
    }

    private var imageTypes: [NSPasteboard.PasteboardType] {
        PasteboardAttachmentDetector.imagePasteboardTypes
    }

    private var rawImageTypePairs: [(NSPasteboard.PasteboardType, String)] {
        PasteboardAttachmentDetector.rawImageTypePairs
    }

    /// - Input: pasteboard.
    /// - Output: результат с изображениями или nil.
    /// - What: пробует сырые image-типы через `ClipboardImage.from`.
    /// - Dependencies: `rawImageTypePairs`, `ClipboardImage.from`.
    private func consumeRawImageData(from pb: NSPasteboard) -> ClipboardPasteResult? {
        for (type, mimeType) in rawImageTypePairs {
            guard let data = pb.data(forType: type),
                  let clipImage = ClipboardImage.from(imageData: data, mimeType: mimeType) else {
                continue
            }
            return ClipboardPasteResult(images: [clipImage])
        }

        return nil
    }

    /// - Input: pasteboard.
    /// - Output: результат или nil.
    /// - What: перебирает все типы элементов и пробует только похожие на изображения.
    /// - Dependencies: `inferredMimeType`, `ClipboardImage.from`.
    private func consumeByScanningAllItemTypes(from pb: NSPasteboard) -> ClipboardPasteResult? {
        guard let items = pb.pasteboardItems else { return nil }

        for item in items {
            for type in item.types {
                // Only probe types that plausibly carry image data — scanning
                // text types would misroute pasted text as image attachments.
                guard PasteboardAttachmentDetector.looksLikeImageType(type) else { continue }
                guard let data = item.data(forType: type), data.count > 32 else { continue }

                if let image = NSImage(data: data),
                   let clipImage = ClipboardImage.from(nsImage: image) {
                    return ClipboardPasteResult(images: [clipImage])
                }

                let mime = inferredMimeType(for: type)
                if let clipImage = ClipboardImage.from(imageData: data, mimeType: mime) {
                    return ClipboardPasteResult(images: [clipImage])
                }
            }
        }

        return nil
    }

    /// - Input: тип pasteboard.
    /// - Output: MIME изображения.
    /// - What: угадывает png/jpeg/heic/… по raw-строке.
    /// - Dependencies: нет.
    private func inferredMimeType(for type: NSPasteboard.PasteboardType) -> String {
        let raw = type.rawValue.lowercased()
        if raw.contains("png") { return "image/png" }
        if raw.contains("jpeg") || raw.contains("jpg") { return "image/jpeg" }
        if raw.contains("heic") { return "image/heic" }
        if raw.contains("heif") { return "image/heif" }
        if raw.contains("tiff") { return "image/tiff" }
        return "image/png"
    }
}
