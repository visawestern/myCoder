import Foundation

/// One indexed file's metadata (plan Раздел 7 Блок 3 п.22).
package struct FileIndexRecord: Codable, Equatable, Sendable {
    package let path: String
    package var hash: String
    package var size: Int
    package var lastModified: TimeInterval
    package var language: String
    /// Bounded UTF-8 text retained for project-file search; nil for binary/unreadable files.
    package var searchableText: String?

    package init(path: String,
         hash: String,
         size: Int,
         lastModified: TimeInterval,
         language: String,
         searchableText: String? = nil) {
        self.path = path
        self.hash = hash
        self.size = size
        self.lastModified = lastModified
        self.language = language
        self.searchableText = searchableText
    }
}
