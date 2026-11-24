import AppKit
import Foundation
import Testing
@testable import myCoder

/// Непокрытые ветви `ClipboardImage`: PNG signature, init(imageData:) для
/// разных mime и consume() на изолированном NSPasteboard (не .general).
@Suite("ClipboardImage — граничные ветви", .serialized)
struct ClipboardImageEdgeTests {

    private let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    @Test("hasPNGSignature: валидная, короткая, не-PNG")
    func sigBytes() {
        #expect(ClipboardImage.hasPNGSignature(Data(signature)))
        #expect(ClipboardImage.hasPNGSignature(Data(signature + [0x00, 0x01])))
        #expect(!ClipboardImage.hasPNGSignature(Data([0x89, 0x50])))
        #expect(!ClipboardImage.hasPNGSignature(Data("plain text".utf8)))
        #expect(!ClipboardImage.hasPNGSignature(Data()))
    }

    @Test("init(imageData:): PNG с сигнатурой, без сигнатуры, пустые данные")
    func imageDataInit() {
        let valid = ClipboardImage(imageData: Data(signature + [0x00]), mimeType: "image/png")
        #expect(valid?.base64.isEmpty == false)
        let invalid = ClipboardImage(imageData: Data("not png".utf8), mimeType: "image/png")
        #expect(invalid == nil)
        #expect(ClipboardImage(imageData: Data(), mimeType: "image/png") == nil)
    }

    @Test("consume(on:): пустой изолированный pasteboard → пустой результат")
    func consumeEmptyPasteboard() {
        let pb = NSPasteboard(name: NSPasteboard.Name("mycoder-test-\(UUID().uuidString)"))
        pb.clearContents()
        let result = ClipboardProvider().consume(on: pb)
        #expect(result.isEmpty)
    }

    @Test("consume(on:): PNG-данные в pasteboard дают изображение")
    func consumePNGData() {
        let pb = NSPasteboard(name: NSPasteboard.Name("mycoder-test-\(UUID().uuidString)"))
        pb.clearContents()
        // Минимальный валидный PNG (1x1) через NSBitmapImageRep.
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        guard let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("failed to make test PNG")
            return
        }
        pb.setData(png, forType: .png)
        let result = ClipboardProvider().consume(on: pb)
        #expect(!result.images.isEmpty)
    }
}
