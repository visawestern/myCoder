import Foundation

/// Labels for already-reported paths, not file identities or evidence of changes.
/// No file-system lookups: unknown absolute roots are never exposed in labels.
package enum ReportedFilePathLabels {
    // A quoted string can represent an absolute path rather than a literal
    // relative filename. Only strip these characters from display fallback;
    // relative parent projection rejects them at component boundaries.
    private static let ambiguousEdges = CharacterSet.whitespacesAndNewlines.union(
        CharacterSet(charactersIn: "\"'\u{0060}‘’“”‚„«»‹›「」『』")
    )

    /// - Input: displayed paths and an optional existing project root.
    /// - Output: deterministic labels for distinct paths in this report.
    /// - What: uses safe relative paths to disambiguate names when possible;
    ///   remaining collisions receive anonymous ordinal suffixes.
    /// - Dependencies: relativePath, basename.
    package static func labels(for paths: [String], projectRoot: String? = nil,
                               preferRelativePaths: Bool = false) -> [String: String] {
        let distinct = Array(Set(paths)).sorted()
        let names = Dictionary(grouping: distinct, by: basename)
        var preferred: [String: String] = [:]
        for path in distinct {
            let name = basename(path)
            if preferRelativePaths || (names[name]?.count ?? 0) > 1 {
                preferred[path] = relativePath(path, projectRoot: projectRoot) ?? name
            } else {
                preferred[path] = name
            }
        }

        // Reserve every original label so an ordinal cannot collide with
        // another reported file whose actual name already contains that suffix.
        let groups = Dictionary(grouping: distinct, by: { preferred[$0] ?? basename($0) })
        var reserved = Set(preferred.values)
        var result = preferred
        for name in groups.keys.sorted() {
            guard let group = groups[name], group.count > 1 else { continue }
            var number = 1
            for path in group {
                var label = "\(name) · #\(number)"
                while reserved.contains(label) {
                    number += 1
                    label = "\(name) · #\(number)"
                }
                result[path] = label
                reserved.insert(label)
                number += 1
            }
        }
        return result
    }

    /// - Input: one reported path.
    /// - Output: only its final component, treating either slash as a separator.
    /// - What: avoids displaying private absolute prefixes even for foreign paths.
    /// - Dependencies: Foundation CharacterSet.
    private static func basename(_ path: String) -> String {
        let separators = CharacterSet(charactersIn: "/\\")
        guard let final = path.components(separatedBy: separators).last(where: { !$0.isEmpty }) else { return "…" }
        let name = final.trimmingCharacters(in: ambiguousEdges)
        // A label cannot reproduce a control/format character or ambiguous
        // component; preserve the original path only as the caller's key.
        guard name != ".", name != "..", isUnambiguousComponent(name) else { return "…" }
        return name
    }

    /// - Input: one reported path and a declared existing project root.
    /// - Output: safe lexical relative path or nil.
    /// - What: refuses traversal, foreign path syntax and unknown absolute roots;
    ///   compares whole project-root components without resolving symlinks or opening files.
    /// - Dependencies: posixComponents.
    private static func relativePath(_ path: String, projectRoot: String?) -> String? {
        guard let components = posixComponents(path), !components.isEmpty else { return nil }
        if path.unicodeScalars.first?.value != 0x2F { // POSIX slash.
            guard let first = components.first,
                  first.unicodeScalars.first?.value != 0x7E, // Tilde.
                  !first.unicodeScalars.contains(where: { $0.value == 0x3A }) else { return nil } // Colon.
            return components.joined(separator: "/")
        }
        guard let projectRoot, projectRoot.unicodeScalars.first?.value == 0x2F,
              let root = posixComponents(projectRoot), !root.isEmpty,
              components.count > root.count,
              zip(components, root).allSatisfy({ $0.0.utf8.elementsEqual($0.1.utf8) }) else { return nil }
        return components.dropFirst(root.count).joined(separator: "/")
    }

    /// - Input: a POSIX-style path.
    /// - Output: whole components excluding harmless "." entries, or nil.
    /// - What: rejects traversal, foreign slash syntax, and ambiguous whitespace
    ///   or control characters before deriving any parent component.
    /// - Dependencies: Foundation CharacterSet, isUnambiguousComponent.
    private static func posixComponents(_ path: String) -> [String]? {
        guard !path.unicodeScalars.contains(where: { $0.value == 0x5C }),
              path == path.trimmingCharacters(in: ambiguousEdges) else { return nil }
        // Use scalar separators: a slash followed by a combining mark may be
        // one Swift Character, but remains a path separator on disk.
        let parts = path.components(separatedBy: CharacterSet(charactersIn: "/")).filter { !$0.isEmpty }
        guard !parts.contains(".."), parts.allSatisfy(isUnambiguousComponent) else { return nil }
        return parts.filter { $0 != "." }
    }

    /// - Input: a single candidate display/path component.
    /// - Output: whether its spelling is unambiguous for display.
    /// - What: rejects edge whitespace/quotes, control, newline and format scalars
    ///   such as bidirectional controls; spaces inside ordinary names are retained.
    /// - Dependencies: Foundation CharacterSet, Unicode scalar category.
    private static func isUnambiguousComponent(_ component: String) -> Bool {
        guard let first = component.unicodeScalars.first, let last = component.unicodeScalars.last,
              component == component.trimmingCharacters(in: ambiguousEdges) else { return false }
        // A leading combining mark can visually attach to UI punctuation.
        switch first.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .initialPunctuation, .finalPunctuation:
            return false
        default: break
        }
        if last.properties.generalCategory == .initialPunctuation
            || last.properties.generalCategory == .finalPunctuation { return false }
        return !component.unicodeScalars.contains { scalar in
            CharacterSet.controlCharacters.contains(scalar)
                || CharacterSet.newlines.contains(scalar)
                || scalar.properties.generalCategory == .format
        }
    }
}
