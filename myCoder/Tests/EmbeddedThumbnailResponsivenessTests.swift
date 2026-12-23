import AppKit
import Foundation
import Synchronization
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderUI

/// Report-only opt-in comparison using the real embedded-image view and a
/// fresh view cache. It never launches the app or creates an AppState.
@MainActor
@Suite("P03 embedded thumbnail responsiveness probe", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_P03"] == "1"))
struct EmbeddedThumbnailResponsivenessTests {
    private static let pulseInterval: TimeInterval = 0.008
    private static let sourceWidth = 2400
    private static let sourceHeight = 1600

    @Test("Report first painted image and main-run-loop gaps independently")
    func coldEmbeddedThumbnail() async throws {
        try NativeMountedQATestHost.requireIsolated()
        let image = try syntheticPNG()
        _ = NSApplication.shared
        for sample in 1...3 {
            let result = try await measure(image)
            print("P03_NATIVE sample=\(sample) input=\(Self.sourceWidth)x\(Self.sourceHeight)"
                  + " first_bitmap_ms=\(ms(result.firstBitmap))"
                  + " max_main_gap_ms=\(ms(result.mainGap)) pulses=\(result.pulseCount)"
                  + " nominal_pulse_ms=\(Int(Self.pulseInterval * 1000))")
        }
    }

    private struct Measurement {
        let firstBitmap: Duration
        let mainGap: Duration
        let pulseCount: Int
    }

    private final class MainRunLoopPulse: Sendable {
        struct Snapshot: Sendable {
            var last: ContinuousClock.Instant
            var longestGap: Duration = .zero
            var count = 0
        }

        private let state: Mutex<Snapshot>
        var snapshot: Snapshot { state.withLock { $0 } }

        init(start: ContinuousClock.Instant) { state = Mutex(Snapshot(last: start)) }

        func tick() {
            let now = ContinuousClock.now
            state.withLock { value in
                value.longestGap = max(value.longestGap, value.last.duration(to: now))
                value.last = now
                value.count += 1
            }
        }
    }

    /// Uses the same offscreen AppKit mounting and bitmap readback as the
    /// existing native fixtures. The timeout protects the fixture, not a
    /// speed requirement. A layout pass alone is not image-readiness proof.
    private func measure(_ image: ClipboardImage) async throws -> Measurement {
        let box = NSRect(x: 0, y: 0, width: 240, height: 160)
        let window = NSWindow(contentRect: box, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -19000, y: -19000))
        defer {
            window.contentView = nil
            window.close()
        }

        let started = ContinuousClock.now
        let pulse = MainRunLoopPulse(start: started)
        let timer = Timer(timeInterval: Self.pulseInterval, repeats: true) { _ in
            pulse.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }

        let host = NSHostingView(rootView: TappableChatImage(image: image, fixedSize: box.size)
            .frame(width: box.width, height: box.height)
            .background(Color.black))
        host.frame = box
        window.contentView = host
        window.orderBack(nil)

        var seen: ContinuousClock.Instant?
        let deadline = started + .seconds(5)
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if seen == nil, showsBothFixtureColors(in: host) { seen = ContinuousClock.now }
            // Cover the initial gap even if an image painted synchronously
            // before the run loop had its first chance to service the timer.
            if let seen, pulse.snapshot.last > seen { break }
            try await Task.sleep(for: .milliseconds(12))
        }
        let firstBitmap = try #require(seen, "The mounted AppKit fixture did not paint the image")
        let sampled = pulse.snapshot
        try #require(sampled.count > 0 && sampled.last > firstBitmap, "The main run loop did not deliver the probe timer")
        return Measurement(firstBitmap: started.duration(to: firstBitmap), mainGap: sampled.longestGap,
                           pulseCount: sampled.count)
    }

    private func syntheticPNG() throws -> ClipboardImage {
        let width = Self.sourceWidth
        let height = Self.sourceHeight
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.88, green: 0.12, blue: 0.12, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0.12, green: 0.88, blue: 0.12, alpha: 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
        let cg = try #require(context.makeImage())
        let bytes = try #require(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
        return ClipboardImage(base64: bytes.base64EncodedString())
    }

    private func showsBothFixtureColors(in host: NSView) -> Bool {
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds),
              bitmap.pixelsWide >= 4, bitmap.pixelsHigh > 0 else { return false }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let y = bitmap.pixelsHigh / 2
        guard let left = bitmap.colorAt(x: bitmap.pixelsWide / 4, y: y)?.usingColorSpace(.sRGB),
              let right = bitmap.colorAt(x: bitmap.pixelsWide * 3 / 4, y: y)?.usingColorSpace(.sRGB) else {
            return false
        }
        return left.redComponent > 0.7 && left.greenComponent < 0.3 && left.blueComponent < 0.3
            && right.greenComponent > 0.7 && right.redComponent < 0.3 && right.blueComponent < 0.3
    }

    private func ms(_ duration: Duration) -> String {
        let parts = duration.components
        let value = Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
        return String(format: "%.2f", value)
    }
}
