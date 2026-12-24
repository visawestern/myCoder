import Foundation

import MyCoderCore
import MyCoderStorage
/// Один визуальный кусок ответа после выделения медиа: проза (selectable),
/// фенс-код (свой спойлер) или инлайн-картинка (свой вью с действиями).
package enum MarkdownMediaSegment: Equatable {
    case prose(String)
    case code(language: String, code: String)
    case image(alt: String, source: String)
}

/// Разбивает markdown на прозу, блоки кода и инлайн-картинки в порядке
/// документа. Переиспользует существующее разбиение фенсов
/// (`MarkdownCodeSegmentLogic`) и затем вырезает `![alt](src)` из прозы —
/// чтобы markdown-синтаксис картинки не печатался текстом, а показывался
/// как изображение (запрос 2026-11-13).
package enum MarkdownMediaSegmentLogic {

    /// - Input: `text` — markdown.
    /// - Output: медиа-сегменты: код, изображения и проза.
    /// - What: обходит сегменты кода и выделяет медиа и прозу.
    /// - Dependencies: `MarkdownCodeSegmentLogic.segments`, `MarkdownMediaSegment`, `flush`.
    package static func segments(from text: String) -> [MarkdownMediaSegment] {
        var result: [MarkdownMediaSegment] = []
        for segment in MarkdownCodeSegmentLogic.segments(from: text) {
            switch segment {
            case .code(let language, let code):
                result.append(.code(language: language, code: code))
            case .prose(let prose):
                result.append(contentsOf: splitImages(in: prose))
            }
        }
        return result
    }

    /// Проза с вырезанными `![alt](src)` вхождениями. Хвостовая/ведущая
    /// пунктуация кусков обрезается: стыки идут в разные вью, и лишние
    /// пробелы ничего не соединяют.
    /// - Input: `prose` — String
    /// - Output: [MarkdownMediaSegment]
    /// - What: Проза с вырезанными `![alt](src)` вхождениями. Хвостовая/ведущая пунктуация кусков обрезается: стыки идут в разные вью, и лишние пробелы ничего не соединяют.
    /// - Dependencies: `MarkdownMediaSegment`, `NSRegularExpression`
    private static func splitImages(in prose: String) -> [MarkdownMediaSegment] {
        // An image match requires the ASCII ! marker. Ordinary prose needs
        // neither construction nor scanning of an image regular expression.
        if !prose.utf8.contains(0x21) {
            let chunk = prose.trimmingCharacters(in: .whitespacesAndNewlines)
            return [.prose(chunk.isEmpty ? prose : chunk)]
        }
        let pattern = #"!\[([^\]]*)\]\(([^()\s]+)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [.prose(prose)]
        }
        let ns = prose as NSString
        var out: [MarkdownMediaSegment] = []
        var last = 0

        /// - Input: границы фрагмента в строке.
        /// - Output: нет.
        /// - What: добавляет trimmed-прозу, если она непустая.
        /// - Dependencies: `out`.
        func flush(from: Int, to: Int) {
            guard to > from else { return }
            let chunk = ns.substring(with: NSRange(location: from, length: to - from))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty { out.append(.prose(chunk)) }
        }

        for match in regex.matches(in: prose, options: [], range: NSRange(location: 0, length: ns.length)) {
            flush(from: last, to: match.range.location)
            let alt = match.numberOfRanges > 1 ? ns.substring(with: match.range(at: 1)) : ""
            let source = match.numberOfRanges > 2 ? ns.substring(with: match.range(at: 2)) : ""
            out.append(.image(alt: alt, source: source))
            last = match.range.location + match.range.length
        }
        flush(from: last, to: ns.length)
        return out.isEmpty ? [.prose(prose)] : out
    }

    /// Проза сообщения ровно в том виде, в каком её получает selectable
    /// markdown-рендерер (без картинок и фенсов). Преварм кеша должен
    /// использовать те же строки, что и вью.
    /// - Input: `text` — String
    /// - Output: [String]
    /// - What: Проза сообщения ровно в том виде, в каком её получает selectable markdown-рендерер (без картинок и фенсов). Преварм кеша должен использовать те же строки, что и вью.
    /// - Dependencies: нет
    package static func proseTexts(from text: String) -> [String] {
        segments(from: text).compactMap { segment in
            guard case .prose(let prose) = segment else { return nil }
            return prose
        }
    }

    /// - Input: тексты сообщений.
    /// - Output: только prose-сегменты по каждому тексту.
    /// - What: разворачивает и конкатенирует результаты перегрузки.
    /// - Dependencies: `proseTexts(from:)`.
    package static func proseTexts(from texts: [String]) -> [String] {
        texts.flatMap { proseTexts(from: $0) }
    }

    /// - Input: independent text values already selected for passive prewarm.
    /// - Output: exact serial prose order, or nil when preparation is cancelled.
    /// - What: only the pure String parser is parallel; rendering/cache writes
    ///   remain in the existing caller. No text is split across workers.
    /// - Dependencies: prewarmTextRanges, proseTexts, Swift structured tasks.
    package static func parallelPrewarmProseTexts(from texts: [String]) async -> [String]? {
        await parallelPrewarmProseTexts(from: texts) { proseTexts(from: $0) }
    }

    private struct IndexedPrewarmProse: Sendable {
        let batchIndex: Int
        let prose: [String]
    }

    /// - Input: text count.
    /// - Output: at most eight nonempty contiguous ranges covering every index.
    /// - What: gives a worker whole independent texts and avoids empty tasks.
    /// - Dependencies: none.
    static func prewarmTextRanges(count: Int) -> [Range<Int>] {
        guard count > 0 else { return [] }
        let workers = min(8, count)
        let perWorker = count / workers
        let extra = count % workers
        return (0..<workers).map { index in
            let start = index * perWorker + min(index, extra)
            return start..<(start + perWorker + (index < extra ? 1 : 0))
        }
    }

    /// - Input: immutable texts and the pure per-text parser.
    /// - Output: ordered complete prose, never a partial result.
    /// - What: collect indexed worker results; reject cancellation before,
    ///   during, or after parsing without returning a cache seed.
    /// - Dependencies: prewarmTextRanges, IndexedPrewarmProse, TaskGroup.
    static func parallelPrewarmProseTexts(
        from texts: [String], parse: @escaping @Sendable (String) -> [String]
    ) async -> [String]? {
        guard !Task.isCancelled else { return nil }
        let ranges = prewarmTextRanges(count: texts.count)
        guard !ranges.isEmpty else { return [] }
        return await withTaskGroup(of: IndexedPrewarmProse?.self, returning: [String]?.self) { group in
            for (batchIndex, range) in ranges.enumerated() {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return nil
                }
                let batch = Array(texts[range])
                group.addTask {
                    var result: [String] = []
                    for text in batch {
                        guard !Task.isCancelled else { return nil }
                        result.append(contentsOf: parse(text))
                        guard !Task.isCancelled else { return nil }
                    }
                    return IndexedPrewarmProse(batchIndex: batchIndex, prose: result)
                }
            }
            var ordered = [[String]](repeating: [], count: ranges.count)
            var completed = 0
            for await batch in group {
                guard let batch, !Task.isCancelled else {
                    group.cancelAll()
                    return nil
                }
                ordered[batch.batchIndex] = batch.prose
                completed += 1
            }
            guard !Task.isCancelled, completed == ranges.count else { return nil }
            return ordered.flatMap { $0 }
        }
    }
}
