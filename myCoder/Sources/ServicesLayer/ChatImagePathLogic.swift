import Foundation

import MyCoderCore
import MyCoderStorage
/// Pure extraction of image paths from a message's text (plan item 13.1).
///
/// A token is an "image path" when:
///   • it looks like a file path (`ChatFileOpenLogic.looksLikeFilePath`);
///   • the path resolves to an EXISTING file (relative → project root);
///   • the file extension is one of the known image extensions.
///
/// The result is used by `ChatImagePathCollageView` to render inline
/// thumbnails under the message text.
///
/// Input: message text, project root (for relative paths), a result bound.
/// Output: ordered, deduplicated absolute paths of existing images.
/// Dependencies: `ChatFileOpenLogic` (detection/resolution).
package enum ChatImagePathLogic {

    /// Image extensions rendered inline as previews.
    package static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "tiff", "svg"
    ]

    /// How many image paths are extracted per message at most.
    package static let maxInlineImages = 6

    /// Extract image paths from free text.
    ///
    /// Input: text; project root; optional bound; optional cache.
    /// Output: unique resolved absolute paths of existing image files.
    /// Dependencies: `ChatImagePathExtractionCache` (memoization),
    /// `ChatFileOpenLogic.resolveFilePath`, `imageExtensions`.
    /// - Input: `text` — String, `projectRoot` — String?, `limit` — Int,
    ///   `cache` — кэш окна (nil — разбор без памяти: фоновая сборка строк,
    ///   результат которой и так ложится в кэш строк).
    /// - Output: [String]
    /// - What: Extract image paths from free text.
    /// - Dependencies: `ChatImagePathExtractionCache`, `ChatFileOpenLogic.resolveFilePath`
    package static func extractImagePaths(from text: String,
                                  projectRoot: String?,
                                  limit: Int = maxInlineImages,
                                  cache: ChatImagePathExtractionCache? = nil) -> [String] {
        if let cache {
            return cache.extractedPaths(from: text, projectRoot: projectRoot, limit: limit)
        }
        return resolvedPaths(in: text, projectRoot: projectRoot, limit: limit) {
            ChatFileOpenLogic.resolveFilePath($0, projectRoot: projectRoot)
        }
    }

    /// Pure resolution core (no caching): maps tokens to existing image paths.
    ///
    /// Input: text; project root; result bound; a resolver that converts a
    /// token into a resolved absolute path (or nil).
    /// Output: ordered, deduplicated absolute paths of existing images.
    /// Dependencies: none — the resolver is injected, so this core is portable
    /// and testable without touching the filesystem.
    /// - Input: `text` — String, `projectRoot` — String?, `limit` — Int, `resolve` — (String) -> String?
    /// - Output: [String]
    /// - What: Pure resolution core (no caching): maps tokens to existing image paths.
    /// - Dependencies: нет
    package static func resolvedPaths(in text: String,
                              projectRoot: String?,
                              limit: Int,
                              resolve: (String) -> String?) -> [String] {
        guard !text.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        for token in tokenize(text) where result.count < limit {
            guard let path = resolve(token) else { continue }
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            guard imageExtensions.contains(ext), seen.insert(path).inserted else { continue }
            result.append(path)
        }
        return result
    }

    /// Split text into candidate path tokens (whitespace/newline separated,
    /// trailing punctuation trimmed by the resolver).
    /// - Input: `text` — произвольный текст.
    /// - Output: кандидаты-токены, разделённые пробелами и переводами строк.
    /// - What: режет текст для поиска путей; пунктуацию срезает резолвер.
    /// - Dependencies: Foundation (`components(separatedBy:)`).
    private static func tokenize(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet.whitespacesAndNewlines)
    }
}
