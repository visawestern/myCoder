import AppKit
import Foundation

import MyCoderCore
import MyCoderStorage
/// AppKit-фабрики `ClipboardImage` (структура данных живёт в Core,
/// модулизация раунд 1): NSImage/данные → base64+PNG.
extension ClipboardImage {
    /// Снимок `NSImage` в данные; при невозможности — пустая картинка
    /// (прежняя семантика `init(nsImage:)`).
    /// - Input: `NSImage`.
    /// - Output: картинка; пустая, если не кодируется в PNG.
    /// - What: обёртка над `from(nsImage:)` с прежней семантикой `init(nsImage:)`.
    /// - Dependencies: AppKit.
    package static func fromAppKit(nsImage: NSImage) -> ClipboardImage {
        if let encoded = Self.from(nsImage: nsImage) {
            return encoded
        }
        return ClipboardImage(base64: "", mimeType: "image/png")
    }

    /// Данные файла/буфера → картинка (прежняя семантика
    /// `init?(imageData:mimeType:)`): PNG как есть, TIFF и прочие —
    /// через NSImage с перекодировкой в PNG.
    /// - Input: байты и заявленный MIME.
    /// - Output: картинка PNG или nil.
    /// - What: PNG как есть, TIFF и прочее — перекодировка в PNG.
    /// - Dependencies: AppKit, `hasPNGSignature`.
    package static func from(imageData: Data, mimeType: String) -> ClipboardImage? {
        guard !imageData.isEmpty else { return nil }
        if mimeType == "image/png", Self.hasPNGSignature(imageData) {
            return ClipboardImage(
                base64: imageData.base64EncodedString(), mimeType: mimeType)
        }
        if mimeType == "image/tiff",
           let rep = NSBitmapImageRep(data: imageData),
           let png = rep.representation(using: .png, properties: [:]) {
            return ClipboardImage(
                base64: png.base64EncodedString(), mimeType: "image/png")
        }
        if let image = NSImage(data: imageData), let encoded = Self.from(nsImage: image) {
            return encoded
        }
        return nil
    }

    /// - Input: `NSImage`.
    /// - Output: картинка PNG или nil.
    /// - What: битмап-представление, затем TIFF, затем CGImage.
    /// - Dependencies: AppKit.
    package static func from(nsImage: NSImage) -> ClipboardImage? {
        for rep in nsImage.representations {
            guard let bitmap = rep as? NSBitmapImageRep,
                  let png = bitmap.representation(using: .png, properties: [:]),
                  !png.isEmpty else { continue }
            return ClipboardImage(base64: png.base64EncodedString(), mimeType: "image/png")
        }

        if let tiff = nsImage.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]),
           !png.isEmpty {
            return ClipboardImage(base64: png.base64EncodedString(), mimeType: "image/png")
        }

        if let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let rep = NSBitmapImageRep(cgImage: cgImage)
            if let png = rep.representation(using: .png, properties: [:]), !png.isEmpty {
                return ClipboardImage(base64: png.base64EncodedString(), mimeType: "image/png")
            }
        }

        return nil
    }
}
