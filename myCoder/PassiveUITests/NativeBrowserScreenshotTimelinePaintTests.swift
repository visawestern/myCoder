import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@MainActor
fileprivate final class NativeBrowserScreenshotGeometry {
    let coordinateSpace = UUID()
    var receipts: [Int: BrowserScreenshotRenderedReceipt] = [:]
    var controlFrame = CGRect.zero

    var witness: BrowserScreenshotLayoutWitness {
        .init(coordinateSpace: coordinateSpace) { [weak self] receipt in
            self?.receipts[receipt.index] = receipt
        }
    }
}

fileprivate final class NativeBrowserScreenshotWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The real production MessageRow, its actual tool inspectors and its
/// asynchronous thumbnail painting. All payloads are synthetic in-memory
/// pixels, not engine screenshots. No visible window, provider or AppState.
@MainActor
@Suite("Native browser screenshot timeline paint", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_BROWSER_SCREENSHOT_TIMELINE"] == "1"
           && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeBrowserScreenshotTimelinePaintTests {
    private static let red = "iVBORw0KGgoAAAANSUhEUgAAAEgAAAAwCAYAAACynDzrAAAAYklEQVR4nO3QsQ0AIAzAsP7/dLkAMZLBQ/bIszOre/N7oB4gQIAAAQoHCBAgQIDCAQIECBCgcIAAAQIEKBwgQIAAAQoHCBAgQIDCAQIECBCgcIAAAQIEKBwgQIAAAQoH6NEBYsnmh3jDvrwAAAAASUVORK5CYII="
    private static let blue = "iVBORw0KGgoAAAANSUhEUgAAAEgAAAAwCAYAAACynDzrAAAAk0lEQVR4nO3OoQEAMAzAoP7/dPdBbRATeGZm97vkAV0e0OUBXR7Q5QFdHtDlAV0e0OUBXR7Q5QFdHtDlAV0e0OUBXR7Q5QFdHtDlAV0e0OUBXR7Q5QFdHtDlAV0e0OUBXR7Q5QFdHtDlAV0e0OUBXR7Q5QFdHtDlAV0e0OUBXR7Q5QFdHtDlAV0e0OUBXR7Q5QHbA3w05ofpMcQuAAAAAElFTkSuQmCC"
    private static let size = NSSize(width: 600, height: 420)

    @Test("Two genuinely decoded screenshots paint between their own real inspector groups, including out-of-order results")
    func exactToolGroupPlacementAndPixels() async throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        // All colors and localization are seeded before constructing the row;
        // both actual inspector groups remain collapsed, so expanded width
        // storage and detail never mount.
        Color.mimo.setTheme(.dark)
        LocalizationRuntime.currentLanguage = .english
        let state = DirectTurnEngineState()
        try #require(state.beginDisplayTool(tool: "browser_fetch", args: #"{"url":"https://first.invalid"}"#, callID: "first"))
        try #require(state.beginDisplayTool(tool: "browser_fetch", args: #"{"url":"https://second.invalid"}"#, callID: "second"))
        try #require(state.finishDisplayTool(tool: "browser_fetch", callID: "second", result: result(Self.blue)))
        try #require(state.finishDisplayTool(tool: "browser_fetch", callID: "first", result: result(Self.red)))
        let message = Message(id: "synthetic-native-browser-timeline", role: .assistant, content: "",
                              parts: state.timelineParts, isFinished: true)
        let geometry = NativeBrowserScreenshotGeometry()
        let mount = try Mount(message: message, geometry: geometry)
        defer { mount.close() }
        let expected: [BrowserScreenshotRenderedKind] = [
            .tools([Data("first".utf8)]), .image(Self.red),
            .tools([Data("second".utf8)]), .image(Self.blue)
        ]
        let deadline = ContinuousClock.now + .seconds(4)
        var sawControl = false
        var painted = false
        var lastOrder = false
        var lastRed = false
        var lastBlue = false
        var diagnostic = "No complete bitmap sample."
        repeat {
            mount.layout()
            let rows = geometry.receipts.sorted { $0.key < $1.key }.map(\.value)
            guard rows.count == 4, rows.map(\.kind) == expected,
                  rows.allSatisfy({ valid($0.frame) }), valid(geometry.controlFrame)
            else {
                try await Task.sleep(for: .milliseconds(15))
                continue
            }
            if let bitmap = mount.bitmap() {
                let normal = isHue(.green, bitmap: bitmap, frame: geometry.controlFrame, flipY: false)
                let flipped = isHue(.green, bitmap: bitmap, frame: geometry.controlFrame, flipY: true)
                if normal != flipped {
                    sawControl = true
                    lastOrder = zip(rows, rows.dropFirst()).allSatisfy { pair in
                        pair.0.frame.maxY <= pair.1.frame.minY + 1
                    }
                    lastRed = isHue(.red, bitmap: bitmap, frame: rows[1].frame, flipY: flipped)
                    lastBlue = isHue(.blue, bitmap: bitmap, frame: rows[3].frame, flipY: flipped)
                    painted = lastOrder && lastRed && lastBlue
                    diagnostic = "bitmap=\(bitmap.pixelsWide)x\(bitmap.pixelsHigh) flipY=\(flipped) "
                        + "frames=\(rows.map(\.frame)) control=\(geometry.controlFrame) "
                        + "order=\(lastOrder) red=\(lastRed) blue=\(lastBlue) "
                        + "R[.1,.25,.5,.75,.9]=\(sampleGrid(bitmap: bitmap, frame: rows[1].frame, flipY: flipped)) "
                        + "B[.1,.25,.5,.75,.9]=\(sampleGrid(bitmap: bitmap, frame: rows[3].frame, flipY: flipped)) "
                        + "controlRGB=\(sampleGrid(bitmap: bitmap, frame: geometry.controlFrame, flipY: flipped))"
                    if painted { break }
                }
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        let rows = geometry.receipts.sorted { $0.key < $1.key }.map(\.value)
        try #require(rows.map(\.kind) == expected, "The real MessageRow did not mount four exact ordered segments.")
        try #require(sawControl, "Independent painted green control did not establish backing bitmap orientation.")
        FileHandle.standardError.write(Data(("MYCODER_SCREENSHOT_NATIVE " + diagnostic + "\n").utf8))
        #expect(lastOrder, "Real segment frames must appear in interleaved tool/image order.")
        #expect(lastRed, "Actual first thumbnail's center must be red.")
        #expect(lastBlue, "Actual second thumbnail's center must be blue.")
        #expect(painted, "Both actual image tiles must paint their own colors directly after their respective real tool group.")
        #expect(!mount.window.isKeyWindow && !mount.window.isMainWindow)
    }

    private func result(_ payload: String) -> String {
        "<untrusted>Synthetic page text\n</untrusted>\nATTACHED_IMAGE:image/png:" + payload
    }

    private func valid(_ frame: CGRect) -> Bool {
        frame.width > 4 && frame.height > 4
            && [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy(\.isFinite)
            && CGRect(origin: .zero, size: Self.size).contains(frame)
    }

    private enum Hue { case red, blue, green }

    private func isHue(_ expected: Hue, bitmap: NSBitmapImageRep, frame: CGRect, flipY: Bool) -> Bool {
        guard let color = pixel(bitmap: bitmap, frame: frame, xFraction: 0.5, flipY: flipY),
              color.alphaComponent > 0.9 else { return false }
        let channels = [color.redComponent, color.greenComponent, color.blueComponent]
        guard channels.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              let low = channels.min(), let high = channels.max(),
              high > 0.8, high - low >= 0.5 else { return false }
        // Backing-bitmap readback is color managed: the observed pure blue
        // decoded tile is sRGB (0.00, 0.27, 0.97). As in the P03 native
        // bitmap oracle, normalize common brightness and contrast and compare
        // disjoint hue regions, rather than demanding zero secondary channels.
        let vertex: [CGFloat]
        switch expected {
        case .red: vertex = [1, 0, 0]
        case .blue: vertex = [0, 0, 1]
        case .green: vertex = [0, 1, 0]
        }
        return zip(channels, vertex).allSatisfy { pair in
            abs((pair.0 - low) / (high - low) - pair.1) < 1.0 / 3.0
        }
    }

    private func pixel(bitmap: NSBitmapImageRep, frame: CGRect, xFraction: CGFloat, flipY: Bool) -> NSColor? {
        let x = Int((frame.minX + frame.width * xFraction) / Self.size.width * CGFloat(bitmap.pixelsWide))
        let unitY = frame.midY / Self.size.height
        let y = Int((flipY ? 1 - unitY : unitY) * CGFloat(bitmap.pixelsHigh))
        guard (0..<bitmap.pixelsWide).contains(x), (0..<bitmap.pixelsHigh).contains(y) else { return nil }
        return bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
    }

    private func sampleGrid(bitmap: NSBitmapImageRep, frame: CGRect, flipY: Bool) -> [String] {
        [CGFloat(0.1), 0.25, 0.5, 0.75, 0.9].map { fraction in
            guard let color = pixel(bitmap: bitmap, frame: frame, xFraction: fraction, flipY: flipY)
            else { return "nil" }
            return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
                .map { String(format: "%.2f", Double($0)) }.joined(separator: ",")
        }
    }

    @MainActor
    private struct Surface: View {
        let message: Message
        let geometry: NativeBrowserScreenshotGeometry

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                // Independent plain SwiftUI control; not the thumbnail decoder.
                Color(red: 0, green: 1, blue: 0)
                    .frame(width: 64, height: 30)
                    .background {
                        GeometryReader { proxy in
                            let frame = proxy.frame(in: .named(geometry.coordinateSpace))
                            Color.clear.onAppear { geometry.controlFrame = frame }
                                .onChange(of: frame) { _, value in geometry.controlFrame = value }
                        }
                    }
                MessageRow(message: message, projectRoot: "/synthetic", theme: .dark)
            }
            .frame(width: NativeBrowserScreenshotTimelinePaintTests.size.width,
                   height: NativeBrowserScreenshotTimelinePaintTests.size.height, alignment: .topLeading)
            .background(Color.black)
            .coordinateSpace(name: geometry.coordinateSpace)
            .environment(\.interfaceFontScale, 1)
            .environment(\.colorScheme, .dark)
            .environment(\.browserScreenshotLayoutWitness, geometry.witness)
        }
    }

    @MainActor
    private final class Mount {
        let host: NSHostingView<Surface>
        let window: NSWindow

        init(message: Message, geometry: NativeBrowserScreenshotGeometry) throws {
            _ = NSApplication.shared
            let screens = NSScreen.screens
            try #require(!screens.isEmpty)
            let frame = NSRect(origin: NSPoint(x: -20_000, y: -20_000),
                               size: NativeBrowserScreenshotTimelinePaintTests.size)
            try #require(screens.allSatisfy { !$0.frame.intersects(frame) })
            host = NSHostingView(rootView: Surface(message: message, geometry: geometry))
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = NativeBrowserScreenshotWindow(contentRect: frame, styleMask: [.borderless],
                                                   backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            do {
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
                window.orderBack(nil)
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) }
                             && !window.isKeyWindow && !window.isMainWindow)
            } catch {
                close()
                throw error
            }
        }

        func layout() {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }

        func bitmap() -> NSBitmapImageRep? {
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
