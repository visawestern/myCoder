import Foundation

import MyCoderCore
import MyCoderStorage
/// Order of the custom-provider settings sections (directive 2026-11-14):
/// the API-key pool stays visible, tool-calling/ACP/quotas live in a spoiler.
/// Kept as a pure contract so a view refactor cannot silently reorder it.
package enum CustomProviderFieldOrder {
    package enum Section: String, Equatable {
        case endpoint
        case apiKeyPool
        case toolCalling
        case acp
        case quotas
    }

    /// Sections in the exact order rendered by the settings form.
    package static let sections: [Section] = [.endpoint, .apiKeyPool, .toolCalling, .acp, .quotas]

    /// Position of a section, or nil when the section is unknown.
    ///
    /// - Input: section identifier.
    /// - Output: zero-based index in the rendered form.
    /// - What: looks the section up in the single ordered declaration.
    /// - Dependencies: `sections` (pure).
    package static func index(of section: Section) -> Int? {
        sections.firstIndex(of: section)
    }

    /// True when the key pool is rendered before every spoiler section.
    ///
    /// - Input: none.
    /// - Output: boolean contract used by the ordering test.
    /// - What: compares the pool index with each collapsed section index.
    /// - Dependencies: `index(of:)`.
    package static func poolPrecedesSpoilers() -> Bool {
        guard let pool = index(of: .apiKeyPool) else { return false }
        return [Section.toolCalling, .acp, .quotas].allSatisfy { section in
            guard let index = index(of: section) else { return false }
            return pool < index
        }
    }
}
