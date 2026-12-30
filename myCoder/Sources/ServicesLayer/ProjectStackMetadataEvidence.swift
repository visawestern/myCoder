import Foundation
import MyCoderCore
import MyCoderStorage

/// A bounded local stack observation only, not an installed-version claim,
/// selected guide, prompt fragment, execution grant or a filesystem scan.
package struct ProjectStackMetadataEvidence: Sendable, Equatable {
    package let verifiedStack: String
    private let rootBytes: Data
    private let manifests: [ProjectTodoBoundedReader.StackManifestWitness]
    private let registeredOwner: RegisteredOwner?

    private struct RegisteredOwner: Sendable, Equatable {
        let owner: OrdinaryStoredHistoryOwner
        let storage: LocalCommandStorageStamp
    }

    /// - Input: this opaque exact root and sorted live manifest witness set.
    /// - Output: stable content identity for a durable subsequent human continuation.
    /// - What: frame every field by its UTF-8 byte length, retaining no body, inode or timestamp across launches.
    /// - Dependencies: byte-exact root/relative paths, verified family and SHA-256 of the observed bounded live bytes.
    package var manifestIdentitySHA256: String {
        var framed = Data()
        /// - Input: one opaque binary identity field.
        /// - Output: the same field appended after its unambiguous decimal byte-length prefix.
        /// - What: preserve path bytes exactly, including separators and punctuation.
        /// - Dependencies: Data and exact UTF-8.
        func append(_ value: Data) {
            framed.append(Data("\(value.count):".utf8))
            framed.append(value)
        }
        append(rootBytes)
        append(Data(verifiedStack.utf8))
        for manifest in manifests {
            append(manifest.relativePath)
            append(Data(manifest.sha256.utf8))
        }
        return VersionedSkillCatalogIdentity.digest(framed)
    }

    /// - Input: exact already saved registered composer owner and original human request.
    /// - Output: stack evidence from the same existing index before and after bounded live manifest reads.
    /// - What: fail closed on changed owner/index/route or absent declarations; retain no manifest body.
    /// - Dependencies: exact Storage metadata and descriptor-relative owned project manifest observation.
    package static func observeOwned(scope: OrdinaryStoredHistoryScope, prompt: String,
                                     database: DatabaseManager) throws -> Self? {
        guard let records = try database.readTaskGuidanceOwnedStackManifestRecords(scope: scope),
              let evidence = observe(projectRoot: scope.owner.storedDirectory, records: records, prompt: prompt,
                                     activeStack: true),
              let latest = try database.readTaskGuidanceOwnedStackManifestRecords(scope: scope),
              records.count == latest.count, zip(records, latest).allSatisfy({
                  $0.path.utf8.elementsEqual($1.path.utf8) && $0.hash.utf8.elementsEqual($1.hash.utf8)
                      && $0.size == $1.size && $0.lastModified == $1.lastModified
                      && $0.language.utf8.elementsEqual($1.language.utf8)
              }), !Task.isCancelled else { return nil }
        return .init(verifiedStack: evidence.verifiedStack, rootBytes: evidence.rootBytes,
            manifests: evidence.manifests, registeredOwner: .init(owner: scope.owner, storage: scope.storage))
    }

    /// - Input: exact root bytes from the existing scoped owner.
    /// - Output: whether this opaque physical manifest observation belongs to that owner root.
    /// - What: never compare normalized or canonically equivalent path spellings.
    /// - Dependencies: exact UTF-8 project root captured during the descriptor read.
    func belongs(toRoot root: Data?) -> Bool { root == rootBytes }

    /// - Input: the proposed exact saved owner and schema/generation of an active guidance scope.
    /// - Output: whether this witness was produced by the registered read for that exact owner.
    /// - What: a raw descriptor-only or same-root different-session witness is not a mounted receipt.
    /// - Dependencies: the existing owned scope snapshot, physical root and storage stamp.
    func matchesRegisteredOwner(_ owner: OrdinaryStoredHistoryOwner, storage: LocalCommandStorageStamp, root: Data?) -> Bool {
        belongs(toRoot: root) && registeredOwner == .init(owner: owner, storage: storage)
    }

    /// - Input: a separate read of the identical bounded descriptors.
    /// - Output: exact physical root/family/file witness match, not authority from another owner.
    /// - What: metadata-only H05 already proves its own owner in Storage; compare precisely the live files.
    /// - Dependencies: bytewise labels, physical root, immutable ordered file witnesses.
    func matchesPhysicalManifest(_ other: Self) -> Bool {
        rootBytes == other.rootBytes && verifiedStack.utf8.elementsEqual(other.verifiedStack.utf8)
            && manifests == other.manifests
    }

    /// - Input: literal human task and already validated normalized task words.
    /// - Output: whether the human actually names the Go language, rather than uses the common verb.
    /// - What: accept unambiguous Golang, proper Go language spelling or explicit lowercase technical phrase;
    ///   ordinary verb phrases such as "go over", "go ahead" or "Go on" are not explicit technology.
    /// - Dependencies: literal token case, fixed technical nouns and bounded task vocabulary.
    private static func explicitlyNamesGo(_ prompt: String, words: Set<String>) -> Bool {
        if words.contains("golang") { return true }
        let tokens = prompt.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let technical: Set<String> = ["language", "code", "module", "package", "compiler", "runtime", "sdk",
                                      "project", "api", "tests", "server", "library"]
        let verbContinuation: Set<String> = ["over", "ahead", "on", "back", "through", "to", "for", "with",
                                             "into", "down", "up", "around", "out", "and"]
        for (index, token) in tokens.enumerated() where token.lowercased() == "go" {
            let next = index + 1 < tokens.count ? tokens[index + 1].lowercased() : ""
            if technical.contains(next) { return true }
            if index > 0, token == "Go" || token == "GO", !verbContinuation.contains(next) { return true }
        }
        return false
    }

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
        observe(projectRoot: projectRoot, records: records, prompt: prompt, activeStack: false)
    }

    /// - Input: bounded owned manifest candidates, authored task and explicit active-stack intent.
    /// - Output: same physical witness, with stricter family specificity for active guidance.
    /// - What: keep inert metadata semantics unchanged; a common Go verb or lone nested manifest is not active stack proof.
    /// - Dependencies: exact descriptor reads, fixed families and literal language intent.
    private static func observe(projectRoot: String, records: [FileIndexRecord],
                                prompt: String, activeStack: Bool) -> Self? {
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
        let requested = Family.allCases.filter {
            !$0.aliases.isDisjoint(with: taskWords)
                && (!activeStack || $0 != .go || explicitlyNamesGo(prompt, words: taskWords))
        }
        let selected: Family
        if requested.isEmpty {
            guard observed.count == 1, let single = observed.first else { return nil }
            selected = single
        } else {
            guard requested.count == 1, let single = requested.first, observed.contains(single) else { return nil }
            selected = single
        }
        if activeStack, requested.isEmpty {
            guard witnesses.contains(where: { $0.relativePath == Data(selected.marker.utf8) }) else { return nil }
        }
        return .init(verifiedStack: selected.label, rootBytes: Data(projectRoot.utf8), manifests: witnesses, registeredOwner: nil)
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
