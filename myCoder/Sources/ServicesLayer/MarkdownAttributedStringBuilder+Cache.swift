import SwiftUI
import AppKit

import MyCoderCore
import MyCoderStorage
extension MarkdownAttributedStringBuilder {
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
        cachedBuildWithStatus(
            text: text,
            fontSize: fontSize,
            textColor: textColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: isLightInterface
        ).attributed
    }

    /// - Input: те же параметры рендера, что у `cachedBuild`.
    /// - Output: пара «строка» и «было ли попадание в кэш».
    /// - What: ищет ключ в кэше, иначе строит, учитывает статистику и кладёт в кэш с вытеснением.
    /// - Dependencies: `key`, `cacheLock`, `cache`, `stats`, `build`, `evictIfNeededLocked`.
    private static func cachedBuildWithStatus(
        text: String,
        fontSize: CGFloat,
        textColor: Color,
        projectRoot: String?,
        codeSettings: CodeDisplaySettings,
        isLightInterface: Bool
    ) -> (attributed: NSAttributedString, wasHit: Bool) {
        let renderKey = key(
            text: text,
            fontSize: fontSize,
            textColor: textColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: isLightInterface
        )

        cacheLock.lock()
        if let cached = cache[renderKey] {
            stats.cacheHits += 1
            cacheLock.unlock()
            return (cached, true)
        }
        stats.cacheMisses += 1
        cacheLock.unlock()

        let started = DispatchTime.now().uptimeNanoseconds
        let built = build(
            text: text,
            fontSize: fontSize,
            textColor: textColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: isLightInterface
        )
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000

        cacheLock.lock()
        stats.buildCount += 1
        stats.buildTotalMilliseconds += elapsedMs
        stats.buildMaxMilliseconds = max(stats.buildMaxMilliseconds, elapsedMs)
        if cache[renderKey] == nil {
            cache[renderKey] = built
            cacheOrder.append(renderKey)
            cacheCharacters += built.length
            evictIfNeededLocked()
        }
        cacheLock.unlock()
        return (built, false)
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
        threshold: Int = 800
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
                isLightInterface: isLightInterface
            )
            if !result.wasHit { built += 1 }
        }
        cacheLock.lock()
        stats.prewarmRuns += 1
        stats.prewarmBuilt += built
        cacheLock.unlock()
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
                isLightInterface: isLightInterface
            ),
            width: width
        )

        cacheLock.lock()
        if let cached = heightCache[heightKey] {
            stats.heightHits += 1
            cacheLock.unlock()
            return cached
        }
        stats.heightMisses += 1
        cacheLock.unlock()

        let started = DispatchTime.now().uptimeNanoseconds
        let height = measure()
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000

        cacheLock.lock()
        stats.heightTotalMilliseconds += elapsedMs
        stats.heightMaxMilliseconds = max(stats.heightMaxMilliseconds, elapsedMs)
        if heightCache[heightKey] == nil {
            heightCache[heightKey] = height
            heightOrder.append(heightKey)
            while heightCache.count > maxHeightEntries, heightOrder.count > 1 {
                let victim = heightOrder.removeFirst()
                heightCache.removeValue(forKey: victim)
            }
        }
        cacheLock.unlock()
        return height
    }

    /// Snapshot of the live counters (thread-safe).
    /// - Input: нет.
    /// - Output: копия счётчиков со свежими размерами кэшей.
    /// - What: снимает статистику под замком.
    /// - Dependencies: `cacheLock`, `stats`, `cache`, `heightCache`, `cacheCharacters`.
    package static func statsSnapshot() -> MarkdownRenderStats {
        cacheLock.lock()
        var copy = stats
        copy.cacheEntries = cache.count
        copy.cacheCharacters = cacheCharacters
        copy.heightEntries = heightCache.count
        cacheLock.unlock()
        return copy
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
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cache[renderKey]
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: обнуляет счётчики статистики под замком.
    /// - Dependencies: `cacheLock`, `stats`, `MarkdownRenderStats`.
    package static func resetStats() {
        cacheLock.lock()
        stats = MarkdownRenderStats()
        cacheLock.unlock()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: увеличивает счётчик обновлений NSView.
    /// - Dependencies: `cacheLock`, `stats`.
    package static func noteNSViewUpdate() {
        cacheLock.lock()
        stats.nsViewUpdates += 1
        cacheLock.unlock()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: увеличивает счётчик вызовов sizeThatFits.
    /// - Dependencies: `cacheLock`, `stats`.
    package static func noteSizeThatFitsCall() {
        cacheLock.lock()
        stats.sizeThatFitsCalls += 1
        cacheLock.unlock()
    }

    /// Drop every cached render and height. Used by tests; also safe to call
    /// on memory pressure.
    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает кэши строк и высот и счётчик символов под замком.
    /// - Dependencies: `cacheLock`, `cache`, `cacheOrder`, `heightCache`, `heightOrder`, `cacheCharacters`.
    package static func clearCaches() {
        cacheLock.lock()
        cache.removeAll()
        cacheOrder.removeAll()
        cacheCharacters = 0
        heightCache.removeAll()
        heightOrder.removeAll()
        cacheLock.unlock()
    }
}
