import Foundation
import Testing
import AppKit
@testable import MyCoderCore
import MyCoderTestSupport

/// Empty-state логотип в тёмной теме должен быть тем же знаком, что и на
/// иконке приложения: бирюзовые линии `#6EE7F2`, а не тёмные `#1A1D29`
/// (последние не видны на тёмном фоне). Проверяем и исходный SVG, и сам PNG,
/// который реально грузит `MiMoLogoLoader`.
@Suite("Dark-theme logo matches the app icon")
struct LogoDarkThemeTests {

    private var runtimeSVG: URL {
        RepoRoot.url.appendingPathComponent("myCoder/Sources/Storage/Resources/myCoderMark.svg")
    }

    private var runtimePNG: URL {
        RepoRoot.url.appendingPathComponent("myCoder/Sources/Storage/Resources/myCoderMark.png")
    }

    @Test func runtimeSVGUsesIconStrokeColor() throws {
        let svg = try String(contentsOf: runtimeSVG, encoding: .utf8)
        let tile = try String(contentsOf: RepoRoot.url
            .appendingPathComponent("myCoder/Resources/brand/mycoder-app-tile.svg"), encoding: .utf8)
        #expect(tile.contains("stroke=\"#6EE7F2\""), "app icon stroke is the reference color")
        #expect(svg.contains("stroke=\"#6EE7F2\""),
                "runtime mark must use the same cyan stroke as the app icon")
        #expect(!svg.contains("stroke=\"#1A1D29\""),
                "dark stroke is invisible on the dark empty-state background")
    }

    @Test func runtimePNGIsCyanNotDark() throws {
        guard let image = NSImage(contentsOf: runtimePNG),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pixels = bitmap.bitmapData,
              bitmap.bitsPerSample == 8, bitmap.samplesPerPixel >= 3 else {
            Issue.record("runtime logo PNG could not be decoded")
            return
        }
        var cyan = 0
        var dark = 0
        let row = bitmap.bytesPerRow
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
                let offset = y * row + x * bitmap.samplesPerPixel
                let r = pixels[offset], g = pixels[offset + 1], b = pixels[offset + 2]
                let a = bitmap.samplesPerPixel == 4 ? pixels[offset + 3] : 255
                guard a > 200 else { continue }
                if r == 0x6E && g == 0xE7 && b == 0xF2 { cyan += 1 }
                if r == 0x1A && g == 0x1D && b == 0x29 { dark += 1 }
            }
        }
        #expect(cyan > 100, "expected a visible cyan mark, got \(cyan) cyan pixels")
        #expect(dark == 0, "dark-stroked mark is invisible on dark theme, got \(dark) pixels")
    }
}
