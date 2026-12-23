// Report-only benchmark. Compile with one production cache version at a time;
// see docs/audit/myCoder-P01-P03-performance-probes.md. No app or window is launched.
import AppKit
import Dispatch
import Foundation

enum SampleError: Error { case imageBuild, wrongImage, duplicatePayload, wrongStats, noPulse }

@MainActor
final class Pulse {
    let clock = ContinuousClock()
    var last = ContinuousClock.now
    var largest = Duration.zero
    var count = 0

    func tick() {
        let now = clock.now
        largest = max(largest, last.duration(to: now))
        last = now
        count += 1
    }
}

@main
struct Benchmark {
    @MainActor
    static func main() async {
        do { try await run() }
        catch { print("probe failed: \(error)"); exit(1) }
    }

    @MainActor
    private static func run() async throws {
        let payloads = try (0..<8).map(payload)
        guard Set(payloads).count == payloads.count else { throw SampleError.duplicatePayload }
        _ = try await measure(payloads) // exclude AppKit/ImageIO initialization from every process

        for position in 1...5 {
            let values = try await measure(payloads)
            print("sample=\(position) cold_thumbnails=\(payloads.count) first_decode_ms=\(ms(values.first)) all_decode_ms=\(ms(values.all)) max_main_queue_gap_ms=\(ms(values.gap)) pulses=\(values.pulses)")
        }
    }

    private static func payload(_ index: Int) throws -> String {
        let width = (index % 2 == 0 ? 2400 : 1800), height = (index % 2 == 0 ? 1600 : 2400)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw SampleError.imageBuild }

        // Synthetic multicolored texture; quarters remain red/green for quality oracle.
        for y in stride(from: 0, to: height, by: 23) {
            for x in stride(from: 0, to: width, by: 19) {
                let shade = Double((x*11 + y*31 + index*19) % 99) / 490.0
                let isLeft = x < width / 2
                context.setFillColor(red: isLeft ? 0.74 + shade : shade,
                                     green: isLeft ? shade : 0.74 + shade, blue: 0.14, alpha: 1)
                context.fill(CGRect(x: x, y: y, width: 19, height: 23))
            }
        }
        guard let image = context.makeImage(),
              let bytes = NSBitmapImageRep(cgImage: image).representation(
                using: index % 2 == 0 ? .png : .jpeg, properties: [.compressionFactor: 0.86])
        else { throw SampleError.imageBuild }
        return bytes.base64EncodedString()
    }

    @MainActor
    private static func measure(_ payloads: [String]) async throws
      -> (first: Duration, all: Duration, gap: Duration, pulses: Int) {
        let cache = ChatBase64ImageCache()
        let pulse = Pulse()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        timer.setEventHandler { @Sendable in MainActor.assumeIsolated { pulse.tick() } }
        timer.resume()
        defer { timer.cancel() }
        try await Task.sleep(for: .milliseconds(15))
        guard pulse.count >= 1 else { throw SampleError.noPulse }
        pulse.last = .now
        pulse.largest = .zero
        pulse.count = 0
        let start = ContinuousClock.now
        var first: Duration?
        var images: [NSImage] = []
        #if AFTER
        // Each visible tile requests its decode from the presentation actor.
        let requests = payloads.map { payload in
            Task { @MainActor in
                let image = await cache.image(forBase64: payload)
                return (AppImageSendableBox(image), start.duration(to: .now))
            }
        }
        for request in requests {
            let (box, elapsed) = await request.value
            guard let image = box.image else { throw SampleError.wrongImage }
            first = min(first ?? elapsed, elapsed)
            images.append(image)
        }
        #else
        for payload in payloads {
            guard let image = cache.image(forBase64: payload) else { throw SampleError.wrongImage }
            if first == nil { first = start.duration(to: .now) }
            images.append(image)
        }
        #endif

        let finished = ContinuousClock.now
        let deadline = finished + .milliseconds(250)
        while pulse.last <= finished && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        guard pulse.last > finished, pulse.count > 0 else { throw SampleError.noPulse }
        guard let first, images.count == payloads.count, cache.stats.decodes == payloads.count else {
            throw SampleError.wrongStats
        }
        let response = (first, start.duration(to: finished), pulse.largest, pulse.count)
        for (index, image) in images.enumerated() { try validate(image, index: index) }
        return response
    }

    @MainActor
    private static func validate(_ image: NSImage, index: Int) throws {
        let w = index % 2 == 0 ? 600 : 450, h = index % 2 == 0 ? 400 : 600
        guard image.size == NSSize(width: w, height: h),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cg.width == w, cg.height == h else {
            print("unexpected size index=\(index) actual=\(image.size) expected=\(w)x\(h)")
            throw SampleError.wrongImage
        }
        let bitmap = NSBitmapImageRep(cgImage: cg)
        guard let left = bitmap.colorAt(x: w/4, y: h/2)?.usingColorSpace(.sRGB),
              let right = bitmap.colorAt(x: w*3/4, y: h/2)?.usingColorSpace(.sRGB),
              left.redComponent > 0.65, left.greenComponent < 0.3,
              right.greenComponent > 0.65, right.redComponent < 0.3
        else { throw SampleError.wrongImage }
    }

    private static func ms(_ duration: Duration) -> String {
        let parts = duration.components
        return String(format: "%.3f", Double(parts.seconds)*1000 + Double(parts.attoseconds)/1e15)
    }
}
