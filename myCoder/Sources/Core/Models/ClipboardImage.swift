import Foundation

/// Изображение из буфера обмена как данные (base64 + MIME).
/// Вынесено в Core (модулизация, раунд 1): AppKit-фабрики живут
/// расширением в приложении (`ClipboardImage+AppKit.swift`).
public struct ClipboardImage: Identifiable, Sendable {
    public let id = UUID()
    public let base64: String
    public let mimeType: String

    public var pngData: Data {
        Data(base64Encoded: base64) ?? Data()
    }

    public init(base64: String, mimeType: String = "image/png") {
        self.base64 = base64
        self.mimeType = mimeType
    }

    /// Guards against non-image payloads (e.g. plain text) being blindly
    /// base64-encoded as PNG when a pasteboard item mislabels its type.
    /// - Input: байты из буфера/файла.
    /// - Output: true, если начинаются с сигнатуры PNG.
    /// - What: сверка первых 8 байт.
    /// - Dependencies: нет.
    public static func hasPNGSignature(_ data: Data) -> Bool {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count >= signature.count else { return false }
        return data.prefix(signature.count).elementsEqual(signature)
    }
}
