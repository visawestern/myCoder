import Foundation
import Testing
import MyCoderServices
@testable import MyCoderUI

/// Optional counter-only observation of the existing actual ordinary-root
/// fixture. Run that one offscreen test in isolation; the counters are
/// process-wide, so results from concurrent tests are not attributable.
/// No reset, cache clear, additional TextKit measurement, or screen draw.
@MainActor
enum NativePassiveRootWidthStats {
    static func baseline(total: Int, drawsToScreen: Bool) -> MarkdownRenderStats? {
        guard !drawsToScreen, total == 20 || total == 200,
              ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_ROOT_WIDTH_STATS"] == "1" else { return nil }
        return MarkdownAttributedStringBuilder.statsSnapshot()
    }

    static func report(_ before: MarkdownRenderStats, total: Int, raw: Int,
                       presented: Int, views: [PathClickTextView]) throws {
        let after = MarkdownAttributedStringBuilder.statsSnapshot()
        let keys = views.compactMap(\.renderPoolKey)
        let distinct = Set(keys).count
        // Both measured cases are actually eager, plain-prose, cold and
        // twenty mounted rows. Their unique text/project render keys fit
        // comfortably in the existing four-thousand-entry height cache.
        try #require(presented == 20 && views.count == presented && keys.count == views.count && distinct == presented)
        let calls = after.sizeThatFitsCalls - before.sizeThatFitsCalls
        let hits = after.heightHits - before.heightHits
        let misses = after.heightMisses - before.heightMisses
        let updates = after.nsViewUpdates - before.nsViewUpdates
        let heightMs = after.heightTotalMilliseconds - before.heightTotalMilliseconds
        try #require(calls >= 0 && hits >= 0 && misses >= 0 && updates >= 0 && heightMs >= 0,
                     "Process counters must not be reset during a focused measurement")
        try #require(calls > 0 && hits + misses > 0 && updates > 0,
                     "The actual native views must have entered the measured layout path")
        // A positive excess warrants investigating temporary proposals;
        // these aggregate counters do not establish exact width identities,
        // avoidability, full native layout time, or real screen paint.
        let excess = max(0, misses - distinct)
        print("P01 native_textkit_width total=\(total) raw=\(raw) presented=\(presented) " +
              "native_views=\(views.count) distinct_render_keys=\(distinct) size_that_fits=\(calls) updates=\(updates) " +
              "height_hits=\(hits) height_misses=\(misses) misses_beyond_one_per_key=\(excess) height_ms=\(heightMs)")
    }

    static func reportTimeout(total: Int, handle: PassiveChatScrollHandle,
                              timing: PassiveVisibleProseOpeningTiming) {
        let snapshot = handle.currentSnapshot(), reading = timing.snapshot()
        print("P01 root timeout total=\(total) mapping=\(handle.hasCurrentNativeMapping) " +
              "offset=\(snapshot.offsetY) max=\(snapshot.maxOffsetY) viewport=\(snapshot.viewportHeight) " +
              "timing=\(reading.status) samples=\(reading.samples)")
    }
}
