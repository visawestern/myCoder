import Foundation
import MyCoderCore
import MyCoderStorage

/// Read-only recommendations from the actual authored project turn.
/// No imported body, guide selection, installation, provider, or tool authority.
@MainActor
package enum PointActualTaskMetadata {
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

    /// - Input: exact draft text and existing point/orchestrator agent mode.
    /// - Output: eligibility to offer a local metadata-only toggle, never a selected guide or verified stack.
    /// - What: require affirmative task-specific engineering/research intent. A short unambiguous
    ///   technical repair without a named language may offer metadata, but must later prove a
    ///   live project family; ambiguous ordinary conversation and command syntax cannot opt in.
    /// - Dependencies: conservative task profile and bounded existing literal task vocabulary.
    package static func isDraftEligible(prompt: String, mode: ContextMode, agentMode: AgentMode) -> Bool {
        guard mode != .normal, let words = ReviewedLocalReferenceTopic.taskWords(prompt),
              let query = VersionedSkillTaskRelevanceQuery(taskText: prompt), query.terms.count >= 2
        else { return false }
        let profile = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: agentMode,
            isSoftwareProject: true).recommendedProfile
        switch profile {
        case .brainstorm: return false
        case .conversation:
            // No broadened execution profile. These are exact metadata-only
            // engineering task phrases; a modifier/retraction falls outside.
            guard agentMode == .build || agentMode == .plan else { return false }
            let concise = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let bare = concise.hasSuffix(".") ? String(concise.dropLast()) : concise
            let engineering = ["cursor pagination", "socket timeout", "cache invalidation", "race condition",
                               "memory leak", "query performance", "thread safety", "dependency graph"]
            return ["fix", "debug", "repair", "review", "test", "implement", "refactor", "research"]
                .contains { verb in engineering.contains { topic in bare == verb + " " + topic } }
        case .research, .deepResearch:
            let technical = Set(["code", "api", "compiler", "database", "network", "protocol", "swift", "rust",
                                 "python", "go", "react", "typescript", "sql", "архитектура", "код", "бд"])
            return !technical.isDisjoint(with: words)
        default: return true
        }
    }

    /// - Input: exact captured project root, its already collected index and the original text.
    /// - Output: one supported, unambiguous live manifest family label.
    /// - What: inspect only the fixed manifest names from the existing scoped index (at most sixteen),
    ///   never scan directories, read the user's profile, trust indexed content, or infer an installed version.
    /// - Dependencies: project-local regular files with a recognized manifest declaration.
    package static func observedStack(projectRoot: String, records: [FileIndexRecord], prompt: String) -> String? {
        guard let taskWords = ReviewedLocalReferenceTopic.taskWords(prompt), projectRoot.hasPrefix("/"),
              projectRoot != "/", !Task.isCancelled else { return nil }
        let root = URL(fileURLWithPath: projectRoot, isDirectory: true)
        guard root.path.utf8.elementsEqual(projectRoot.utf8) else { return nil }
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
            guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) }),
                  seen.insert(Data(relative.utf8)).inserted else { continue }
            candidates.append((family, relative))
            // A project with more manifest candidates is ambiguous for this small adapter.
            if candidates.count > 16 { return nil }
        }
        guard !candidates.isEmpty,
              let reader = ProjectTodoBoundedReader(root: root, exactOwnedRoot: projectRoot) else { return nil }
        let requested = Family.allCases.filter { !$0.aliases.isDisjoint(with: taskWords) }
        let observed = Set(candidates.compactMap { family, file -> Family? in
            guard !Task.isCancelled,
                  case let .data(bytes) = reader.read(relativePath: file, limit: 16_384),
                  let text = String(data: bytes, encoding: .utf8), family.recognizes(text) else { return nil }
            return family
        })
        guard reader.stillOwnsRoot(root), !Task.isCancelled else { return nil }
        if requested.isEmpty { return observed.count == 1 ? observed.first?.label : nil }
        guard requested.count == 1, let family = requested.first, observed.contains(family) else { return nil }
        return family.label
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

    /// Local-only preparation; visible metadata is published only after the
    /// outer composer's final owner callback and a fresh saved-row/shelf check.
    package struct Prepared {
        fileprivate let owner: PointSkillRecommendationProjection.Owner
        fileprivate let scope: OrdinaryStoredHistoryScope
        fileprivate let stack: String
        fileprivate let rowID: Int64
        fileprivate let createdAtSeconds: Int64
        fileprivate let page: VersionedSkillTaskRelevancePage
        fileprivate let suggestions: [PointRequestSnapshot.Guide]
    }

    /// - Input: current saved point/orchestrator owner, original text, already captured predecessor and index.
    /// - Output: up to five exact, actionable-only-by-human metadata suggestions with observed topic reasons.
    /// - What: verify the newest actual human row before/after retrieval and exact current catalog/shelf;
    ///   use task classification only for applicability and literal original task bytes for the query.
    /// - Dependencies: scoped SQLite read witnesses, bounded family observation and metadata-only SQL.
    package static func prepareRecommendations(prompt: String, agentMode: AgentMode, storedScope: OrdinaryStoredHistoryScope,
                                         records: [FileIndexRecord], owner: PointSkillRecommendationProjection.Owner,
                                         database: DatabaseManager, current: () -> PointSkillRecommendationProjection.Owner?)
        throws -> Prepared? {
        guard !Task.isCancelled, current() == owner, owner.matchesPrompt(prompt),
              isDraftEligible(prompt: prompt, mode: owner.mode, agentMode: agentMode),
              storedScope.storage.generation == owner.generation,
              storedScope.owner.sessionID.utf8.elementsEqual(owner.scope.sessionID.utf8),
              storedScope.owner.storedDirectory.utf8.elementsEqual(owner.scope.projectRoot.utf8),
              storedScope.owner.storedProjectID.utf8.elementsEqual(owner.scope.projectRoot.utf8),
              database.pointMemoryOwnerProof(scope: owner.scope, expectedGeneration: owner.generation,
                    requestUserID: owner.userID) == .requestOwnerMatched else { return nil }
        let first = try database.readTaskGuidanceLatestHuman(owner: storedScope.owner, expectedStorage: storedScope.storage,
            userID: owner.userID, rawAuthoredText: prompt)
        guard let stack = observedStack(projectRoot: owner.scope.projectRoot, records: records, prompt: prompt),
              let query = VersionedSkillTaskRelevanceQuery(taskText: prompt, stack: stack,
                limit: PointSkillRecommendationProjection.maximumRecommendations), query.terms.count >= 2,
              let page = try database.searchVersionedSkillsForTask(query, expectedGeneration: owner.generation),
              page.catalogRevision == owner.catalogRevision, page.query == query,
              current() == owner, !Task.isCancelled,
              observedStack(projectRoot: owner.scope.projectRoot, records: records, prompt: prompt) == stack
        else { return nil }
        let last = try database.readTaskGuidanceLatestHuman(owner: storedScope.owner, expectedStorage: storedScope.storage,
            userID: owner.userID, rawAuthoredText: prompt)
        guard first.rowID == last.rowID, first.createdAtSeconds == last.createdAtSeconds,
              try database.isVersionedSkillTaskRelevanceCurrent(page) else { return nil }
        let suggestions: [PointRequestSnapshot.Guide] = page.matches.compactMap { match in
            let hit = match.edition
            guard hit.isCurrent, match.hasMultipleTopics, hit.licenseID?.isEmpty == false,
                  hit.stack?.contains(where: { $0.utf8.elementsEqual(stack.utf8) }) == true,
                  let edition = PointSkillRecommendationProjection.Edition(hit: hit),
                  !hit.name.isEmpty, PointTaskEvent.excerpt(hit.name).utf8.elementsEqual(hit.name.utf8)
            else { return nil }
            let source = edition.sourceOrigin + "/" + edition.sourceLocator
            guard PointTaskEvent.excerpt(source).utf8.elementsEqual(source.utf8) else { return nil }
            return .init(id: edition.guideID, version: edition.versionLabel, title: hit.name, source: source,
                revision: edition.sourceRevision, status: .metadata, editionSHA256: edition.bodySHA256,
                declaredStack: stack, matchedTopics: match.matchedTopics.map(\.token))
        }
        return .init(owner: owner, scope: storedScope, stack: stack, rowID: first.rowID,
                     createdAtSeconds: first.createdAtSeconds, page: page, suggestions: suggestions)
    }

    /// - Input: the exact captured metadata page and the outer caller's freshly observed owner.
    /// - Output: local inert suggestions only if live stack, latest physical user and shelf still agree.
    /// - What: the last external owner callback precedes these checks; no later callback can
    ///   revive a hidden/restored edition or replace the human row before local publication.
    /// - Dependencies: exact scoped file observation and query-only SQLite witnesses.
    package static func metadataForPublication(_ prepared: Prepared, prompt: String, records: [FileIndexRecord],
                                               database: DatabaseManager,
                                               currentOwner: PointSkillRecommendationProjection.Owner?) throws
        -> [PointRequestSnapshot.Guide]? {
        guard !Task.isCancelled, currentOwner == prepared.owner, prepared.owner.matchesPrompt(prompt),
              observedStack(projectRoot: prepared.owner.scope.projectRoot, records: records, prompt: prompt)
                == prepared.stack else { return nil }
        let latest = try database.readTaskGuidanceLatestHuman(owner: prepared.scope.owner,
            expectedStorage: prepared.scope.storage, userID: prepared.owner.userID, rawAuthoredText: prompt)
        guard latest.rowID == prepared.rowID, latest.createdAtSeconds == prepared.createdAtSeconds,
              try database.isVersionedSkillTaskRelevanceCurrent(prepared.page), !Task.isCancelled else { return nil }
        return prepared.suggestions
    }

    /// - Input: original text/owner and exact live witnesses for a direct bounded metadata observation.
    /// - Output: verified local recommendations, never a body or a guide action.
    /// - What: shared two-stage preparation and publication, also available to independent service fixtures.
    /// - Dependencies: prepareRecommendations, metadataForPublication.
    package static func recommendations(prompt: String, agentMode: AgentMode, storedScope: OrdinaryStoredHistoryScope,
                                         records: [FileIndexRecord], owner: PointSkillRecommendationProjection.Owner,
                                         database: DatabaseManager, current: () -> PointSkillRecommendationProjection.Owner?)
        throws -> [PointRequestSnapshot.Guide] {
        guard let prepared = try prepareRecommendations(prompt: prompt, agentMode: agentMode,
            storedScope: storedScope, records: records, owner: owner, database: database, current: current)
        else { return [] }
        return try metadataForPublication(prepared, prompt: prompt, records: records,
            database: database, currentOwner: current()) ?? []
    }
}
