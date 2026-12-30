import Foundation
import MyCoderCore
import MyCoderStorage

/// A bounded local stack observation only, not an installed-version claim,
/// selected guide, prompt fragment, execution grant or a filesystem scan.
package struct ProjectStackMetadataEvidence: Sendable, Equatable {
    package let verifiedStack: String
    private let rootBytes: Data
    private let manifests: [ProjectTodoBoundedReader.StackManifestWitness]

    private enum Family: CaseIterable, Hashable {
        case swift, rust, python, go

        var label: String {
            switch self {
            case .swift: "Swift"
            case .rust: "Rust"
            case .python: "Python"
            case .go: "Go"
            }
        }

        var marker: String {
            switch self {
            case .swift: "Package.swift"
            case .rust: "Cargo.toml"
            case .python: "pyproject.toml"
            case .go: "go.mod"
            }
        }

        var aliases: Set<String> {
            switch self {
            case .swift: ["swift", "swiftpm", "swiftui"]
            case .rust: ["rust", "cargo"]
            case .python: ["python", "pyproject"]
            case .go: ["go", "golang"]
            }
        }

        /// - Input: bounded live manifest text, not index-provided content.
        /// - Output: conservative project ecosystem observation, not a version claim.
        /// - What: require a declaration in the expected manifest before recommending by stack.
        /// - Dependencies: existing standard project manifest names.
        func recognizes(_ text: String) -> Bool {
            switch self {
            case .swift:
                return text.hasPrefix("// swift-tools-version:") && text.contains("import PackageDescription")
            case .rust:
                return text.split(separator: "\n").contains { ["[package]", "[workspace]"].contains($0.trimmingCharacters(in: .whitespaces)) }
            case .python:
                return text.split(separator: "\n").contains { ["[project]", "[build-system]"].contains($0.trimmingCharacters(in: .whitespaces)) }
            case .go:
                return text.split(separator: "\n").contains { $0.hasPrefix("module ") && $0.count > 7 }
            }
        }
    }

    /// - Input: exact project root, its existing bounded index and original authored task.
    /// - Output: one supported stack label with exact owned root/file identity receipts.
    /// - What: fixed manifest names only; all admitted candidates must be complete,
    ///   physically contained, current live declarations. Do not infer installed versions.
    /// - Dependencies: existing index metadata, ProjectTodoBoundedReader and benign task words.
    package static func observe(projectRoot: String, records: [FileIndexRecord],
                                prompt: String) -> Self? {
        guard let taskWords = ReviewedLocalReferenceTopic.taskWords(prompt), projectRoot.hasPrefix("/"),
              projectRoot != "/", !Task.isCancelled else { return nil }
        let root = URL(fileURLWithPath: projectRoot, isDirectory: true)
        guard root.path.utf8.elementsEqual(projectRoot.utf8),
              let candidates = candidates(projectRoot: projectRoot, records: records), !candidates.isEmpty,
              let reader = ProjectTodoBoundedReader(root: root, exactOwnedRoot: projectRoot) else { return nil }
        var observed = Set<Family>()
        var witnesses: [ProjectTodoBoundedReader.StackManifestWitness] = []
        for (family, path) in candidates {
            guard !Task.isCancelled, let read = reader.readStackManifest(relativePath: path),
                  let text = String(data: read.bytes, encoding: .utf8),
                  family.recognizes(text) else { return nil }
            observed.insert(family)
            witnesses.append(read.witness)
        }
        guard reader.stillOwnsRoot(root), !Task.isCancelled else { return nil }
        let requested = Family.allCases.filter { !$0.aliases.isDisjoint(with: taskWords) }
        let selected: Family
        if requested.isEmpty {
            guard observed.count == 1, let single = observed.first else { return nil }
            selected = single
        } else {
            guard requested.count == 1, let single = requested.first, observed.contains(single) else { return nil }
            selected = single
        }
        return .init(verifiedStack: selected.label, rootBytes: Data(projectRoot.utf8), manifests: witnesses)
    }

    /// - Input: exact project root and previously collected index records.
    /// - Output: at most sixteen unique, deterministic owned relative manifest paths.
    /// - What: ignore foreign absolute paths, reject traversal and ambiguous oversized candidate lists.
    /// - Dependencies: fixed family markers and byte-exact owner prefix.
    private static func candidates(projectRoot: String, records: [FileIndexRecord]) -> [(Family, String)]? {
        var candidates: [(Family, String)] = []
        var seen = Set<Data>()
        let exactRoots = ownedRootPrefixes(projectRoot)
        for record in records {
            guard let family = Family.allCases.first(where: { $0.marker == (record.path as NSString).lastPathComponent }) else { continue }
            let relative: String
            if record.path.hasPrefix("/") {
                guard let prefix = exactRoots.first(where: { record.path.utf8.starts(with: $0.utf8) }) else { continue }
                relative = String(decoding: record.path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
            } else { relative = record.path }
            let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) })
            else { return nil }
            guard seen.insert(Data(relative.utf8)).inserted else { continue }
            candidates.append((family, relative))
            guard candidates.count <= 16 else { return nil }
        }
        return candidates.sorted { $0.1.utf8.lexicographicallyPrecedes($1.1.utf8) }
    }

    /// - Input: exact registered project root bytes.
    /// - Output: own absolute path prefix and, on Darwin only, its fixed system alias.
    /// - What: does not resolve filesystem symlinks, case or Unicode aliases.
    /// - Dependencies: lexical owner spelling.
    private static func ownedRootPrefixes(_ root: String) -> [String] {
        #if canImport(Darwin)
        if root.hasPrefix("/private/tmp/") || root.hasPrefix("/private/var/") {
            return [root + "/", String(root.dropFirst(8)) + "/"]
        }
        if root.hasPrefix("/tmp/") || root.hasPrefix("/var/") {
            return [root + "/", "/private" + root + "/"]
        }
        #endif
        return [root + "/"]
    }

}
