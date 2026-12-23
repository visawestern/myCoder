import AppKit
import Foundation
import Synchronization
import Testing
@testable import MyCoderServices

@Suite("Embedded chat thumbnails")
struct ChatBase64ImageCacheTests {
    @Test("Cold decode started from the main actor runs off the main thread")
    @MainActor
    func coldDecodeIsOffMain() async {
        let decodedOnMain = Mutex<Bool?>(nil)
        let cache = ChatBase64ImageCache(decode: { _ in
            decodedOnMain.withLock { $0 = Self.isOnMainThread() }
            return Self.makeImage()
        })
        #expect(Self.isOnMainThread())
        #expect(await cache.image(forBase64: "cold") != nil)
        #expect(decodedOnMain.withLock { $0 } == false)
    }

    @Test("Same payload decodes once and the subsequent view gets the cached image")
    func memoizesDecode() async {
        let decodes = Mutex(0)
        let cache = ChatBase64ImageCache(decode: { _ in
            decodes.withLock { $0 += 1 }
            return Self.makeImage()
        })
        let first = await cache.image(forBase64: "same")
        let second = await cache.image(forBase64: "same")
        #expect(first != nil)
        #expect(first === second)
        #expect(decodes.withLock { $0 } == 1)
        #expect(cache.stats.hits == 1)
    }

    @Test("Concurrent rows share the exact pending decode")
    func coalescesPendingDecode() async {
        let gate = DecodeGate()
        let cache = ChatBase64ImageCache(decode: { _ in
            await gate.wait()
            return Self.makeImage()
        })
        async let first = cache.image(forBase64: "shared")
        async let second = cache.image(forBase64: "shared")
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while cache.stats.coalesced == 0 && clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        await gate.release()

        let (one, two) = await (first, second)
        #expect(one != nil)
        #expect(one === two)
        #expect(await gate.calls == 1)
        #expect(cache.stats.coalesced == 1)
        #expect(cache.stats.stores == 1)
    }

    @Test("Invalid payload returns nil and is not cached")
    func invalidPayloadNotCached() async {
        let decodes = Mutex(0)
        let cache = ChatBase64ImageCache(decode: { _ in
            decodes.withLock { $0 += 1 }
            return nil
        })
        #expect(await cache.image(forBase64: "!!!not-base64!!!") == nil)
        #expect(await cache.image(forBase64: "!!!not-base64!!!") == nil)
        #expect(decodes.withLock { $0 } == 2)
        #expect(cache.stats.stores == 0)
    }

    @Test("A full cache evicts the oldest payload")
    func evictsOldest() async {
        let cache = ChatBase64ImageCache(maxEntries: 4, decode: { _ in Self.makeImage() })
        for index in 0..<5 {
            _ = await cache.image(forBase64: "payload-\(index)")
        }
        _ = await cache.image(forBase64: "payload-0")
        #expect(cache.stats.decodes == 6)
        #expect(cache.stats.evictions == 2)
    }

    @Test("Reset clears entries and counters")
    func resetClears() async {
        let cache = ChatBase64ImageCache(decode: { _ in Self.makeImage() })
        _ = await cache.image(forBase64: "x")
        cache.resetForTesting()
        #expect(cache.stats.decodes == 0)
        _ = await cache.image(forBase64: "x")
        #expect(cache.stats.decodes == 1)
        #expect(cache.stats.hits == 0)
    }

    @Test("Production thumbnail keeps aspect ratio and original preview stays full-size")
    func productionDecodeThumbnails() async throws {
        let original = try #require(Self.png(width: 1200, height: 900))
        let cache = ChatBase64ImageCache()
        let loaded = await cache.image(forBase64: original.base64EncodedString())
        let image = try #require(loaded)
        #expect(image.size == NSSize(width: 600, height: 450))
        let preview = try #require(NSImage(data: original))
        let imageRep = try #require(preview.representations.first)
        #expect(imageRep.pixelsWide == 1200)
        #expect(imageRep.pixelsHigh == 900)
    }

    private actor DecodeGate {
        private(set) var calls = 0
        private var released = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            calls += 1
            guard !released else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func release() {
            released = true
            for waiter in waiters { waiter.resume() }
            waiters.removeAll()
        }
    }

    // Observe the OS thread synchronously; the async check itself need not suspend.
    private static func isOnMainThread() -> Bool { Thread.isMainThread }

    private static func png(width: Int, height: Int) -> Data? {
        guard let cg = bitmap(width: width, height: height) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    private static func makeImage() -> NSImage {
        guard let cg = bitmap(width: 8, height: 8) else { return NSImage() }
        return NSImage(cgImage: cg, size: NSSize(width: 8, height: 8))
    }

    private static func bitmap(width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
