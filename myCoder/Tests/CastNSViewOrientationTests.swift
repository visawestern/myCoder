import AppKit
import Foundation
import Testing
@testable import myCoder

/// Регрессия owner-report 2026-12-12: каст браузера рисовался вверх ногами,
/// потому что `CGContext.draw` не учитывает flipped-систему координат NSView.
/// Верх исходного кадра обязан оставаться сверху и после отрисовки.
@MainActor
@Suite("CastNSView — ориентация кадра")
struct CastNSViewOrientationTests {

    @Test("Верх кадра остаётся сверху, а не уезжает вниз")
    func frameIsDrawnUpright() throws {
        let side = 4
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let offset = (y * side + x) * 4
                // Верхняя половина — красная, нижняя — синяя.
                if y < side / 2 {
                    bytes[offset] = 255
                    bytes[offset + 1] = 0
                    bytes[offset + 2] = 0
                } else {
                    bytes[offset] = 0
                    bytes[offset + 1] = 0
                    bytes[offset + 2] = 255
                }
                bytes[offset + 3] = 255
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(
            width: side,
            height: side,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))

        let view = CastNSView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        view.frameImage = image
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)

        let data = try #require(rep.bitmapData)
        let bytesPerPixel = max(1, rep.bitsPerPixel / 8)
        let x = min(rep.pixelsWide - 1, rep.pixelsWide / 2)
        let y = min(rep.pixelsHigh - 1, max(0, rep.pixelsHigh / 8))
        let offset = y * rep.bytesPerRow + x * bytesPerPixel
        let red = data[offset]
        let blue = data[offset + 2]

        #expect(red > 180, "верх кадра должен быть красным (исходный верх), получено r=\(red) b=\(blue)")
        #expect(blue < 80)
    }
}
