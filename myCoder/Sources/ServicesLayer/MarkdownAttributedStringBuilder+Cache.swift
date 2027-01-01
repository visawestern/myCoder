import SwiftUI
import AppKit
import os

import MyCoderCore
import MyCoderStorage
extension MarkdownAttributedStringBuilder {
    /// Height values are scalars, but their exact keys retain entire source
    /// strings. Bound that independent logical UTF-8 payload as well as count.
    /// A repeated width/profile is counted separately; this is not process RAM.
    package static let maxHeightTextUTF8Bytes = 16_000_000

    private struct HeightEntry {
        let value: CGFloat
        let sourceTextUTF8Bytes: Int
    }

    private struct CacheState {
        var cache: [RenderKey: NSAttributedString] = [:]
        var cacheOrder: [RenderKey] = []
        var cacheCharacters = 0
        var heightCache: [HeightKey: HeightEntry] = [:]
        var heightOrder: [HeightKey] = []
        var heightTextUTF8Bytes = 0
        var generation: UInt64 = 0
        var stats = MarkdownRenderStats()

        /// - Input: нет (использует состояние под блокировкой).
        /// - Output: нет.
        /// - What: FIFO-вытеснение только атрибутированных строк; может оставить одну запись сверх бюджета.
        /// - Dependencies: maxCacheEntries, maxCacheCharacters.
        mutating func evictRendersIfNeeded() {
            while (cache.count > maxCacheEntries || cacheCharacters > maxCacheCharacters),
                  cacheOrder.count > 1 {
                let victim = cacheOrder.removeFirst()
                if let removed = cache.removeValue(forKey: victim) {
                    cacheCharacters -= removed.length
                }
            }
        }

        /// - Input: existing exact-key height cache and FIFO.
        /// - Output: none.
        /// - What: bounds independent retained source text, without changing a height
        ///   or compressing/rounding its width; uses stored size under the lock.
        /// - Dependencies: maxHeightEntries, maxHeightTextUTF8Bytes.
        mutating func evictHeightsIfNeeded() {
            var evictedCount = 0
            while (heightCache.count > maxHeightEntries || heightTextUTF8Bytes > maxHeightTextUTF8Bytes),
                  evictedCount < heightOrder.count {
                let victim = heightOrder[evictedCount]
                evictedCount += 1
                if let removed = heightCache.removeValue(forKey: victim) {
                    heightTextUTF8Bytes -= removed.sourceTextUTF8Bytes
                }
            }
            if evictedCount > 0 { heightOrder.removeFirst(evictedCount) }
        }
    }

    // Foundation does not declare NSAttributedString Sendable. The only
    // objects allowed across this lock are the immutable renders produced by
    // render(), with immutable attributes; the state itself never escapes.
    // Nothing involving parsing, measuring, or caller code happens under it.
    private static let cacheLock = OSAllocatedUnfairLock(uncheckedState: CacheState())
    /// - Input: `text`, `fontSize`, `textColor`, `projectRoot`, `codeSettings`, `isLightInterface`.
    /// - Output: отрендеренная строка из кэша или после сборки.
    /// - What: кэширующий фасад `cachedBuildWithStatus`.
    /// - Dependencies: `cachedBuildWithStatus`.
    package static func cachedBuild(
        text: String,
        fontSize: CGFloat,
        textColor: Color,
        projectRoot: String? = nil,
        codeSettings: CodeDisplaySettings = .default,
        isLightInterface: Bool = Color.mimo.isLightTheme
    ) -> NSAttributedString {
        cachedBuild(text: text, fontSize: fontSize, textColor: textColor,
                    projectRoot: projectRoot, codeSettings: codeSettings,
                    isLightInterface: isLightInterface, appThemeOverride: nil)
    }

    /// - Input: render profile and an optional explicit application theme.
    /// - Output: attributed text from the same shared render cache.
    /// - What: keys and builds using the exact supplied palette snapshot.
    /// - Dependencies: cachedBuildWithStatus.
    package static func cachedBuild(
        text: String, fontSize: CGFloat, textColor: Color, projectRoot: String?,
        codeSettings: CodeDisplaySettings, isLightInterface: Bool, appThemeOverride: AppTheme?
    ) -> NSAttributedString {
        cachedBuildWithStatus(
            text: text,
            fontSize: fontSize,
            textColor: textColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: isLightInterface,
            appThemeOverride: appThemeOverride
        ).attributed
    }

    /// - Input: the current explicit render profile.
    /// - Output: attributed text and its exact cache key, from one lookup.
    /// - What: lets a detached view carry the profile actually rendered rather
    ///   than the obsolete profile from its initial creation.
    /// - Dependencies: cachedBuildWithStatus.
    package static func cachedBuildWithKey(
        text: String, fontSize: CGFloat, textColor: Color, projectRoot: String?,
        codeSettings: CodeDisplaySettings, isLightInterface: Bool, appThemeOverride: AppTheme?
    ) -> (attributed: NSAttributedString, key: RenderKey) {
        let built = cachedBuildWithStatus(
            text: text, fontSize: fontSize, textColor: textColor,
            projectRoot: projectRoot, codeSettings: codeSettings,
            isLightInterface: isLightInterface, appThemeOverride: appThemeOverride
        )
        return (built.attributed, built.key)
    }

    /// - Input: те же параметры рендера, что у `cachedBuild`.
    /// - Output: строка, попадание в кэш и точный профиль.
    /// - What: ищет ключ в кэше, иначе строит, учитывает статистику и кладёт в кэш с вытеснением.
    /// - Dependencies: `key`, `cacheLock`, `cache`, `stats`, `build`, `CacheState.evictRendersIfNeeded`.
    private static func cachedBuildWithStatus(
        text: String,
        fontSize: CGFloat,
        textColor: Color,
        projectRoot: String?,
        codeSettings: CodeDisplaySettings,
        isLightInterface: Bool,
        appThemeOverride: AppTheme? = nil
    ) -> (attributed: NSAttributedString, wasHit: Bool, key: RenderKey) {
        let renderKey = key(
            text: text,
            fontSize: fontSize,
            textColor: textColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: isLightInterface,
            appThemeOverride: appThemeOverride
        )

        let lookup = cacheLock.withLockUnchecked { state -> (hit: NSAttributedString?, generation: UInt64) in
            if let cached = state.cache[renderKey] {
                state.stats.cacheHits += 1
                return (cached, state.generation)
            }
            state.stats.cacheMisses += 1
            return (nil, state.generation)
        }
        if let cached = lookup.hit { return (cached, true, renderKey) }

        let started = DispatchTime.now().uptimeNanoseconds
        let built = render(
            text: text,
            fontSize: fontSize,
            textColor: textColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: isLightInterface,
            appTheme: renderKey.appTheme
        )
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000

        let length = built.length
        cacheLock.withLockUnchecked { state in
            state.stats.buildCount += 1
            state.stats.buildTotalMilliseconds += elapsedMs
            state.stats.buildMaxMilliseconds = max(state.stats.buildMaxMilliseconds, elapsedMs)
            // A render started before clearCaches() may finish, but cannot
            // put a previous palette's result back into the new generation.
            guard state.generation == lookup.generation, state.cache[renderKey] == nil else { return }
            state.cache[renderKey] = built
            state.cacheOrder.append(renderKey)
            state.cacheCharacters += length
            state.evictRendersIfNeeded()
        }
        return (built, false, renderKey)
    }

    /// Pre-render the prose segments of large messages right after history
    /// loads, so the first time their row appears the attributed string is
    /// already built. `texts` must be exactly the strings handed to
    /// `SelectableMarkdownTextView` (prose only, code fences excluded) and
    /// `fontSize`/`textColor` must match that renderer, otherwise every entry
    /// misses the cache and the work is wasted.
    ///
    /// Returns the number of entries actually built (cache misses).
    @discardableResult
    /// - Input: `texts`; параметры рендера; `threshold` — минимальная длина текста.
    /// - Output: число реально построенных записей.
    /// - What: прогревает кэш для длинных сообщений после загрузки истории.
    /// - Dependencies: `cachedBuildWithStatus`, `cacheLock`, `stats`.
    package static func prewarm(
        texts: [String],
        fontSize: CGFloat,
        textColor: Color,
        projectRoot: String?,
        codeSettings: CodeDisplaySettings = .default,
        isLightInterface: Bool,
        threshold: Int = 800,
        appThemeOverride: AppTheme? = nil
    ) -> Int {
        guard !texts.isEmpty else { return 0 }
        var built = 0
        for text in texts where text.count >= threshold {
            if Task.isCancelled { break }
            let result = cachedBuildWithStatus(
                text: text,
                fontSize: fontSize,
                textColor: textColor,
                projectRoot: projectRoot,
                codeSettings: codeSettings,
                isLightInterface: isLightInterface,
                appThemeOverride: appThemeOverride
            )
            if !result.wasHit { built += 1 }
        }
        cacheLock.withLock { [built] state in
            state.stats.prewarmRuns += 1
            state.stats.prewarmBuilt += built
        }
        return built
    }

    /// Height of the laid-out text at `width`, cached by the full render
    /// profile. Re-measuring the same message on every SwiftUI pass was the
    /// other half of the scroll stall.
    /// - Input: параметры рендера, `width`, `measure` — замер высоты.
    /// - Output: высота текста при этой ширине.
    /// - What: кэширует высоту по полному ключу рендера и ширине, считает попадания и промахи.
    /// - Dependencies: `key`, `HeightKey`, `heightCache`, `heightOrder`, `maxHeightEntries`, `cacheLock`, `stats`.
    package static func cachedMeasuredHeight(
        text: String,
        fontSize: CGFloat,
        textColor: Color,
        projectRoot: String?,
        codeSettings: CodeDisplaySettings,
        isLightInterface: Bool,
        width: CGFloat,
        measure: () -> CGFloat
    ) -> CGFloat {
        cachedMeasuredHeight(text: text, fontSize: fontSize, textColor: textColor,
                             projectRoot: projectRoot, codeSettings: codeSettings,
                             isLightInterface: isLightInterface, width: width,
                             appThemeOverride: nil, measure: measure)
    }

    /// - Input: height profile, optional exact application theme, and measurement callback.
    /// - Output: a measured or cached layout height.
    /// - What: shares the ordinary height cache using the supplied palette snapshot.
    /// - Dependencies: key, HeightKey, cacheLock, measure.
    package static func cachedMeasuredHeight(
        text: String, fontSize: CGFloat, textColor: Color, projectRoot: String?,
        codeSettings: CodeDisplaySettings, isLightInterface: Bool, width: CGFloat,
        appThemeOverride: AppTheme?, measure: () -> CGFloat
    ) -> CGFloat {
        guard width > 0 else { return 1 }
        // Exact width is part of the key. Rounding looked tempting but a
        // sub-point change can move a line break, and a stale height would
        // clip the message; a repeated identical proposal still hits.
        let heightKey = HeightKey(
            render: key(
                text: text,
                fontSize: fontSize,
                textColor: textColor,
                projectRoot: projectRoot,
                codeSettings: codeSettings,
                isLightInterface: isLightInterface,
                appThemeOverride: appThemeOverride
            ),
            width: width
        )

        let lookup = cacheLock.withLock { state -> (hit: CGFloat?, generation: UInt64) in
            if let cached = state.heightCache[heightKey] {
                state.stats.heightHits += 1
                return (cached.value, state.generation)
            }
            state.stats.heightMisses += 1
            return (nil, state.generation)
        }
        if let cached = lookup.hit { return cached }

        let started = DispatchTime.now().uptimeNanoseconds
        let height = measure()
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        // Count the source payload outside the lock, only on a cache miss.
        let sourceTextBytes = heightKey.render.text.utf8.count

        cacheLock.withLock { state in
            state.stats.heightTotalMilliseconds += elapsedMs
            state.stats.heightMaxMilliseconds = max(state.stats.heightMaxMilliseconds, elapsedMs)
            guard state.generation == lookup.generation, state.heightCache[heightKey] == nil,
                  sourceTextBytes <= maxHeightTextUTF8Bytes else { return }
            state.heightCache[heightKey] = HeightEntry(value: height, sourceTextUTF8Bytes: sourceTextBytes)
            state.heightOrder.append(heightKey)
            state.heightTextUTF8Bytes += sourceTextBytes
            state.evictHeightsIfNeeded()
        }
        return height
    }

    /// - Input: none.
    /// - Output: height entries, FIFO keys and logical retained source UTF-8 bytes.
    /// - What: read-only accounting; does not inspect text, measure or touch recency.
    /// - Dependencies: cacheLock.
    package static func heightCacheOccupancy() -> (entries: Int, orderedEntries: Int, sourceTextUTF8Bytes: Int) {
        cacheLock.withLock { state in
            (state.heightCache.count, state.heightOrder.count, state.heightTextUTF8Bytes)
        }
    }

    /// Snapshot of the live counters (thread-safe).
    /// - Input: нет.
    /// - Output: копия счётчиков со свежими размерами кэшей.
    /// - What: снимает статистику под замком.
    /// - Dependencies: `cacheLock`, `stats`, `cache`, `heightCache`, `cacheCharacters`.
    package static func statsSnapshot() -> MarkdownRenderStats {
        cacheLock.withLock { state in
            var copy = state.stats
            copy.cacheEntries = state.cache.count
            copy.cacheCharacters = state.cacheCharacters
            copy.heightEntries = state.heightCache.count
            return copy
        }
    }

    /// Whether an attributed string for this exact render profile is already
    /// cached. Used by tests to prove that prewarming seeded the same entries
    /// the renderer asks for.
    /// - Input: параметры рендера.
    /// - Output: закэшированная строка или nil.
    /// - What: проверяет наличие записи по ключу без сборки (для тестов прогрева).
    /// - Dependencies: `key`, `cacheLock`, `cache`.
    package static func cachedAttributedString(
        text: String,
        fontSize: CGFloat,
        textColor: Color,
        projectRoot: String?,
        codeSettings: CodeDisplaySettings,
        isLightInterface: Bool
    ) -> NSAttributedString? {
        let renderKey = key(
            text: text,
            fontSize: fontSize,
            textColor: textColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: isLightInterface
        )
        return cacheLock.withLockUnchecked { $0.cache[renderKey] }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: обнуляет счётчики статистики под замком.
    /// - Dependencies: `cacheLock`, `stats`, `MarkdownRenderStats`.
    package static func resetStats() {
        cacheLock.withLock { $0.stats = MarkdownRenderStats() }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: увеличивает счётчик обновлений NSView.
    /// - Dependencies: `cacheLock`, `stats`.
    package static func noteNSViewUpdate() {
        cacheLock.withLock { $0.stats.nsViewUpdates += 1 }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: увеличивает счётчик вызовов sizeThatFits.
    /// - Dependencies: `cacheLock`, `stats`.
    package static func noteSizeThatFitsCall() {
        cacheLock.withLock { $0.stats.sizeThatFitsCalls += 1 }
    }

    /// Drop every cached render and height. Used by tests; also safe to call
    /// on memory pressure.
    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает кэши строк и высот и счётчик символов под замком.
    /// - Dependencies: `cacheLock`, `cache`, `cacheOrder`, `heightCache`, `heightOrder`, `cacheCharacters`.
    package static func clearCaches() {
        cacheLock.withLock { state in
            state.generation &+= 1
            state.cache.removeAll()
            state.cacheOrder.removeAll()
            state.cacheCharacters = 0
            state.heightCache.removeAll()
            state.heightOrder.removeAll()
            state.heightTextUTF8Bytes = 0
        }
    }
}
