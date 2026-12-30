import Foundation
import MyCoderCore
import MyCoderStorage

/// Orders only already-selected data. Workers have no file, model, tool or database access.
package enum PointMaterialPreparation {
    package typealias Material = PointRequestSnapshot.Material

    package struct Result: Sendable {
        package let preparation: SendContextPreparation
        package let materials: [Material]
    }

    /// - Input: previously scoped user memories, current prompt.
    /// - Output: only related, traceable facts for ranking and planning.
    /// - What: reject unrelated chat facts before the decision/preference fallback in the ranker.
    /// - Dependencies: ContextQueryPlanner.
    package static func relevant(_ chunks: [ProjectMemoryChunk], to prompt: String) -> [ProjectMemoryChunk] {
        let plan = ContextQueryPlanner.plan(for: prompt)
        let terms = (plan.terms + plan.symbols).map { $0.lowercased() }.filter { $0.count >= 3 }
        let candidates = chunks.filter { chunk in
            guard chunk.sourceMessageID?.isEmpty == false else { return false }
            let text = chunk.text.lowercased()
            return terms.contains { text.contains($0) || chunk.tags.contains($0) }
        }
        return ProjectMemoryRanker.rank(candidates, query: prompt, limit: 5)
    }

    /// - Input: retained facts with primary sources in the active chat only.
    /// - Output: live constraints and explicitly accepted decisions for the compiler.
    /// - What: unreviewed model statements stay out of the task state.
    /// - Dependencies: typed observations and request-local evidence.
    package static func ledger(session: String, root: String, goal: String?,
                               sources: [PointTaskEvent]) -> TaskLedger? {
        let decisions = sources.compactMap { fact -> String? in
            switch fact.kind {
            case .decision: return fact.detail
            case .requirement: return "Requirement · " + fact.detail
            case .observed: return "User verified · " + fact.detail
            case .failed: return "User observed a failure · " + fact.detail
            default: return nil
            }
        }
        let ledger = TaskLedger(sessionID: session, projectPath: root, goal: goal,
                                constraints: sources.filter { $0.kind == .constraint }.map(\.detail),
                                decisions: decisions, entities: [], artifacts: [], openQuestions: [],
                                coverage: [], sourceMessageIDs: [], updatedAt: Int64(Date().timeIntervalSince1970))
        return ledger.isEmpty ? nil : ledger
    }

    /// - Input: the final pack, authorized candidates and the current goal.
    /// - Output: sources that are actually present in the current request.
    /// - What: do not promote rejected candidates or earlier goal text into the saved receipt.
    /// - Dependencies: compiler memory IDs, rendered sections and ledger summary.
    package static func references(pack: CompiledContextPack?, candidates: [ProjectMemoryChunk],
                                   goal: String?) -> [PointRequestSnapshot.Reference] {
        guard let pack else { return [] }
        var items: [PointRequestSnapshot.Reference] = []
        if let goal, !goal.isEmpty, pack.ledgerSummary?.contains(goal) == true,
           pack.sections.contains(where: { $0.title == "Состояние задачи" && $0.body.contains(goal) }) {
            items.append(.init(kind: .goal, detail: goal))
        }
        guard let memory = pack.sections.first(where: { $0.title == "Память проекта" }) else { return items }
        for id in pack.memoryIDs.prefix(5) {
            guard let chunk = candidates.first(where: { $0.id.utf8.elementsEqual(id.utf8) }),
                  let source = chunk.sourceMessageID, !source.isEmpty,
                  memory.body.contains(chunk.text), memory.body.contains(source) else { continue }
            items.append(.init(kind: .memory, detail: chunk.text, source: source,
                               date: Date(timeIntervalSince1970: TimeInterval(chunk.updatedAt))))
        }
        return items
    }

    /// - Input: current request and chat-scoped facts with no workspace.
    /// - Output: pack limited to the request, active facts and explicit goal.
    /// - What: let a standalone chat reuse accepted notes without touching a directory.
    /// - Dependencies: TurnContextCompiler rendering only.
    static func standalone(message: String, ledger: TaskLedger, systemPrompt: String?, language: AppLanguage = .russian) -> CompiledContextPack {
        let state = ledger.summary(language: language)
        let sections = [ContextSection(title: "Запрос", body: message),
                        ContextSection(title: "Состояние задачи", body: state)]
        let text = TurnContextCompiler.render(sections: sections, unknowns: [], dropped: [], language: language)
        let unit = TurnContextCompiler.bytesPerToken
        return CompiledContextPack(sections: sections, citations: [], unknowns: [],
            manifest: ContextManifest(included: [], dropped: [], considered: 0),
            estimatedTokens: (text.utf8.count + unit - 1) / unit, text: text, memoryIDs: [],
            ledgerSummary: state, planStatus: nil, systemPrompt: systemPrompt, language: language)
    }

    // PointRequestSnapshot persists the first 96 material references only.
    private static let receiptCapacity = 96

    private struct Item: Sendable {
        let index: Int
        let section: ContextSection
        let ordinal: Int
        let key: String
        let digest: String
    }

    /// - Input: a completed pack for the current request and previous compact references.
    /// - Output: wire text and presentation built from the same sections in the same order.
    /// - What: retain the order of unchanged sections. Never restore missing bodies from history.
    /// - Dependencies: existing renderer and measured, already-budgeted section contents.
    package static func prepare(_ input: SendContextPreparation, previous: [Material],
                                workers: Int = 8) async -> Result {
        let bounded = Array(previous.prefix(receiptCapacity))
        let previous = Set(bounded.map(\.key)).count == bounded.count ? bounded : []
        guard let pack = input.pack else {
            var isolated = input
            isolated.onlyCurrentRequest = true
            return Result(preparation: isolated, materials: missing(previous, present: []))
        }
        let current = pack.sections.filter { $0.title != "Запрос" && $0.title != "История чата" }
        let items = await fingerprint(current, workers: workers)
        let (ordered, receipts) = order(items, previous: previous)
        let sections = pack.sections.filter { $0.title == "Запрос" } + ordered.map(\.section)
        let text = TurnContextCompiler.render(
            sections: sections, unknowns: pack.unknowns, dropped: pack.manifest.dropped,
            detailedDrop: pack.detailedDrop, language: pack.language
        )
        let output = CompiledContextPack(
            sections: sections, citations: pack.citations, unknowns: pack.unknowns, manifest: pack.manifest,
            estimatedTokens: (text.utf8.count + TurnContextCompiler.bytesPerToken - 1) / TurnContextCompiler.bytesPerToken,
            text: text, memoryIDs: pack.memoryIDs, ledgerSummary: pack.ledgerSummary,
            planStatus: pack.planStatus, systemPrompt: pack.systemPrompt,
            language: pack.language, detailedDrop: pack.detailedDrop
        )
        var isolated = SendContextPreparation(modelText: text, pack: output, warning: input.warning, status: input.status)
        isolated.onlyCurrentRequest = true
        return Result(preparation: isolated, materials: receipts)
    }

    /// - Input: the sections selected for this request only.
    /// - Output: per-section hashes in input order regardless of worker scheduling.
    /// - What: reuse a bounded number of workers, keeping repeated titles distinct.
    /// - Dependencies: PointRequestSnapshot.digest.
    private static func fingerprint(_ sections: [ContextSection], workers: Int) async -> [Item] {
        guard !sections.isEmpty else { return [] }
        var counts: [Data: Int] = [:]
        let ordinals = sections.map { section in
            let title = Data(section.title.utf8)
            counts[title, default: 0] += 1
            return counts[title, default: 0]
        }
        let width = min(8, max(1, workers), sections.count)
        return await withTaskGroup(of: [Item].self) { group in
            for start in 0..<width {
                group.addTask {
                    stride(from: start, to: sections.count, by: width).map { index in
                        Item(index: index, section: sections[index], ordinal: ordinals[index],
                             key: materialKey(title: sections[index].title, ordinal: ordinals[index]),
                             digest: PointRequestSnapshot.digest(sections[index].body))
                    }
                }
            }
            var output: [Item] = []
            for await batch in group { output.append(contentsOf: batch) }
            return output.sorted { $0.index < $1.index }
        }
    }

    /// - Input: exact current title and occurrence ordinal.
    /// - Output: existing byte-exact material locator digest.
    /// - What: preserve compatibility with persisted title/ordinal receipts.
    /// - Dependencies: PointRequestSnapshot.digest.
    private static func materialKey(title: String, ordinal: Int) -> String {
        PointRequestSnapshot.digest(title + "\0" + String(ordinal))
    }

    /// - Input: current fingerprints and previous compact receipt, no prior bodies.
    /// - Output: same current sections, with old keys retained for exact same-title/body material.
    /// - What: a reordered repeated title does not turn unchanged bodies into changes.
    ///   Reserve exact matches before reassigning new/changed material, within the
    ///   existing persisted maximum of 96 ordinal references per prior receipt.
    /// - Dependencies: exact title/ordinal and body digests; no label matching.
    private static func stableKeys(_ items: [Item], previous: [Material]) -> ([Item], Set<Int>) {
        guard !previous.isEmpty else { return (items, []) }
        let live = previous.filter { $0.status != .missing }
        let byKey = Dictionary(live.map { ($0.key, $0.fingerprint) }, uniquingKeysWith: { first, _ in first })
        let byDigest = Dictionary(grouping: live, by: \.fingerprint)
        var keys: [Int: String] = [:]
        var used: Set<String> = []
        for item in items where item.ordinal <= receiptCapacity && byKey[item.key] == item.digest {
            if used.insert(item.key).inserted { keys[item.index] = item.key }
        }
        matchSameTitle(items, byDigest: byDigest, keys: &keys, used: &used)
        let retained = Set(keys.keys)
        let positions = Dictionary(uniqueKeysWithValues: live.enumerated().map { ($0.element.key, $0.offset) })
        /// - Input: current item; Output: stable order rank.
        /// - What: only explicit exact matches reuse a prior position.
        /// - Dependencies: captured live receipt positions.
        func rank(_ item: Item) -> Int {
            if let key = keys[item.index], let old = positions[key] { return old }
            return previous.count + item.index
        }
        let ordered = items.sorted { rank($0) < rank($1) }
        // All retained matches fit into the receipt prefix. Allocate this
        // prefix before the overflow so future matching can recover every
        // persisted ordinal within the same bounded 96-key grammar.
        guard assignUnmatched(ordered.prefix(receiptCapacity), maxOrdinal: receiptCapacity, keys: &keys, used: &used),
              assignUnmatched(ordered.dropFirst(receiptCapacity), maxOrdinal: nil, keys: &keys, used: &used)
        else { return (items, []) }
        let resolved = ordered.map { item in
            Item(index: item.index, section: item.section, ordinal: item.ordinal,
                 key: keys[item.index] ?? item.key, digest: item.digest)
        }
        return (resolved, retained)
    }

    /// - Input: unmatched current body digests and prior live digest references.
    /// - Output: exact old occurrence keys for same byte-exact title and body only.
    /// - What: old label/basename and Unicode canonical aliases never prove title
    ///   identity; compute at most 96 known-format keys lazily per affected title.
    /// - Dependencies: existing material key format and one-use old references.
    private static func matchSameTitle(_ items: [Item], byDigest: [String: [Material]],
                                       keys: inout [Int: String], used: inout Set<String>) {
        var possible: [Data: Set<String>] = [:]
        for item in items where keys[item.index] == nil {
            guard let candidates = byDigest[item.digest],
                  candidates.contains(where: { !used.contains($0.key) }) else { continue }
            let titleBytes = Data(item.section.title.utf8)
            let allowed: Set<String>
            if let cached = possible[titleBytes] {
                allowed = cached
            } else {
                allowed = Set((1...receiptCapacity).map { materialKey(title: item.section.title, ordinal: $0) })
                possible[titleBytes] = allowed
            }
            if let old = candidates.first(where: { allowed.contains($0.key) && !used.contains($0.key) }) {
                keys[item.index] = old.key
                used.insert(old.key)
            }
        }
    }

    /// - Input: one ordered receipt segment, assigned keys and optional persisted ordinal bound.
    /// - Output: whether all unmatched sections received unique keys.
    /// - What: reserve untouched natural keys before resolving collisions, without
    ///   permitting an overflow section to displace the persisted prefix.
    /// - Dependencies: existing title/ordinal digest and unusedKey.
    private static func assignUnmatched(_ items: ArraySlice<Item>, maxOrdinal: Int?,
                                        keys: inout [Int: String], used: inout Set<String>) -> Bool {
        for item in items where keys[item.index] == nil {
            guard maxOrdinal.map({ item.ordinal <= $0 }) != false else { continue }
            if used.insert(item.key).inserted { keys[item.index] = item.key }
        }
        for item in items where keys[item.index] == nil {
            guard let key = unusedKey(title: item.section.title, used: used, maxOrdinal: maxOrdinal) else { return false }
            used.insert(key)
            keys[item.index] = key
        }
        return true
    }

    /// - Input: exact title, used keys and optional maximum persisted ordinal.
    /// - Output: lowest free occurrence key, or nil if no unique key can be made.
    /// - What: after rematching, new material may not duplicate a retained key.
    /// - Dependencies: bounded current key count and existing digest format.
    private static func unusedKey(title: String, used: Set<String>, maxOrdinal: Int?) -> String? {
        for ordinal in 1...(maxOrdinal ?? used.count + 1) {
            let key = materialKey(title: title, ordinal: ordinal)
            if !used.contains(key) { return key }
        }
        return nil
    }

    /// - Input: compiled sections and the previous receipt.
    /// - Output: ordered sections and a material delta.
    /// - What: preserve the relative order of identical material before adding current changes.
    /// - Dependencies: section keys and body digests.
    private static func order(_ items: [Item], previous: [Material]) -> ([Item], [Material]) {
        let prior = Set(previous.filter { $0.status != .missing }.map(\.key))
        let (ordered, retained) = stableKeys(items, previous: previous)
        let receipts = ordered.map { item in
            let status: Material.Status = retained.contains(item.index) ? .unchanged
                : (prior.contains(item.key) ? .changed : .added)
            let title = item.section.title
            let label = title.hasPrefix("/") ? URL(fileURLWithPath: title).lastPathComponent : title
            return Material(key: item.key, label: PointTaskEvent.excerpt(label),
                            fingerprint: item.digest, status: status)
        }
        return (ordered, receipts + missing(previous, present: Set(ordered.map(\.key))))
    }

    /// - Input: previous receipt and current keys.
    /// - Output: one-time absence markers.
    /// - What: report removed material without sending stale content.
    /// - Dependencies: material keys.
    private static func missing(_ previous: [Material], present: Set<String>) -> [Material] {
        previous.filter { $0.status != .missing && !present.contains($0.key) }.map {
            Material(key: $0.key, label: $0.label, fingerprint: "", status: .missing)
        }
    }
}
