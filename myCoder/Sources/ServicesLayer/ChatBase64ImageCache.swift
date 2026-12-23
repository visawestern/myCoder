import AppKit
import Foundation
import ImageIO
import Synchronization

/// Counters for the window's bounded inline decode cache.
package struct ChatBase64ImageStats: Sendable {
    package var hits = 0
    package var coalesced = 0
    package var decodes = 0
    package var stores = 0
    package var evictions = 0
}

/// Memoizes display-sized images by exact payload. A cold decode is shared
/// across visible rows and runs off the presentation actor.
package final class ChatBase64ImageCache: Sendable {
    private static let maximumPixelSize = 600
    private let maxEntries: Int
    private let decode: @Sendable (String) async -> NSImage?

    /// A reservation has identity so a retired decode cannot publish over
    /// a new request for the same payload.
    private final class PendingDecode: Sendable {
        let task: Task<AppImageSendableBox, Never>

        init(_ task: Task<AppImageSendableBox, Never>) { self.task = task }
    }

    private struct State: Sendable {
        var stats = ChatBase64ImageStats()
        var cache: [String: NSImage] = [:]
        var order: [String] = []
        var inFlight: [String: PendingDecode] = [:]
    }

    private let state = Mutex(State())
    package var stats: ChatBase64ImageStats { state.withLock { $0.stats } }

    package init(maxEntries: Int = 96, decode: (@Sendable (String) async -> NSImage?)? = nil) {
        self.maxEntries = max(1, maxEntries)
        self.decode = decode ?? { Self.decodeThumbnail($0) }
    }

    private enum Lookup {
        case cached(NSImage)
        case pending(PendingDecode)
    }

    /// - Input: exact base64 payload.
    /// - Output: display-sized image, or nil if it cannot be decoded.
    /// - What: reuses cached or pending work; no decode on the caller's actor.
    /// - Dependencies: Mutex, detached decode and ImageIO.
    package func image(forBase64 base64: String) async -> NSImage? {
        let lookup = state.withLock { state -> Lookup in
            if let hit = state.cache[base64] {
                state.stats.hits += 1
                return .cached(hit)
            }
            if let pending = state.inFlight[base64] {
                state.stats.coalesced += 1
                return .pending(pending)
            }

            let task = Task.detached(priority: .utility) { [decode] in
                AppImageSendableBox(await decode(base64))
            }
            let pending = PendingDecode(task)
            state.inFlight[base64] = pending
            return .pending(pending)
        }

        switch lookup {
        case .cached(let image): return image
        case .pending(let pending):
            let box = await pending.task.value
            publish(box.image, for: base64, pending: pending)
            return box.image
        }
    }

    /// - Input: decoded image, payload and matching pending request.
    /// - Output: none.
    /// - What: publishes at most once and evicts the oldest entry.
    /// - Dependencies: Mutex, PendingDecode.
    private func publish(_ image: NSImage?, for base64: String, pending: PendingDecode) {
        state.withLock { state in
            guard state.inFlight[base64] === pending else { return }
            state.inFlight.removeValue(forKey: base64)
            guard let image else { return }
            state.cache[base64] = image
            state.order.append(base64)
            state.stats.decodes += 1
            state.stats.stores += 1
            if state.order.count > maxEntries {
                let victim = state.order.removeFirst()
                state.cache.removeValue(forKey: victim)
                state.stats.evictions += 1
            }
        }
    }

    /// - Input: base64-encoded image bytes.
    /// - Output: eagerly decoded thumbnail, or nil.
    /// - What: decodes to at most 600px, preserving orientation; full image
    ///   loading stays in the preview sheet.
    /// - Dependencies: Foundation, ImageIO and AppKit fallback.
    private static func decodeThumbnail(_ base64: String) -> NSImage? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
           let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceShouldCacheImmediately: true,
               kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
           ] as CFDictionary) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return fallbackThumbnail(from: data)
    }

    /// - Input: bytes unsupported by the ImageIO thumbnail path.
    /// - Output: bounded raster image, or nil.
    /// - What: preserves the AppKit fallback without passing a lazy,
    ///   full-size representation back to the presentation actor.
    /// - Dependencies: NSImage and CGContext.
    private static func fallbackThumbnail(from data: Data) -> NSImage? {
        guard let image = NSImage(data: data),
              image.size.width.isFinite, image.size.width > 0,
              image.size.height.isFinite, image.size.height > 0 else { return nil }
        let factor = min(1, CGFloat(maximumPixelSize) / max(image.size.width, image.size.height))
        let width = max(1, Int((image.size.width * factor).rounded()))
        let height = max(1, Int((image.size.height * factor).rounded()))
        var rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let source = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let output = context.makeImage() else { return nil }
        return NSImage(cgImage: output, size: NSSize(width: width, height: height))
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: clears entries, pending reservations and counters for tests.
    /// - Dependencies: Mutex.
    package func resetForTesting() {
        state.withLock { $0 = State() }
    }
}
