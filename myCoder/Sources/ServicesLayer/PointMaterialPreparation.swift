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

    private struct Item: Sendable {
        let index: Int
        let section: ContextSection
        let key: String
        let digest: String
    }

    /// - Input: a completed pack for the current request and previous compact references.
    /// - Output: wire text and presentation built from the same sections in the same order.
    /// - What: retain the order of unchanged sections. Never restore missing bodies from history.
    /// - Dependencies: existing renderer and measured, already-budgeted section contents.
    package static func prepare(_ input: SendContextPreparation, previous: [Material],
                                workers: Int = 8) async -> Result {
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
        let keys = sections.map { section in
            let title = Data(section.title.utf8)
            counts[title, default: 0] += 1
            return PointRequestSnapshot.digest(section.title + "\0" + String(counts[title, default: 0]))
        }
        let width = min(8, max(1, workers), sections.count)
        return await withTaskGroup(of: [Item].self) { group in
            for start in 0..<width {
                group.addTask {
                    stride(from: start, to: sections.count, by: width).map { index in
                        Item(index: index, section: sections[index], key: keys[index],
                             digest: PointRequestSnapshot.digest(sections[index].body))
                    }
                }
            }
            var output: [Item] = []
            for await batch in group { output.append(contentsOf: batch) }
            return output.sorted { $0.index < $1.index }
        }
    }

    /// - Input: compiled sections and the previous receipt.
    /// - Output: ordered sections and a material delta.
    /// - What: preserve the relative order of identical material before adding current changes.
    /// - Dependencies: section keys and body digests.
    private static func order(_ items: [Item], previous: [Material]) -> ([Item], [Material]) {
        var prior: [String: (Int, String)] = [:]
        for (index, item) in previous.enumerated() where item.status != .missing {
            prior[item.key] = (index, item.fingerprint)
        }
        /// - Input: a current section.
        /// - Output: its stable sort position.
        /// - What: only unchanged sections inherit their previous position.
        /// - Dependencies: prior keys, digests and original order.
        func position(_ item: Item) -> Int {
            if let old = prior[item.key], old.1 == item.digest { return old.0 }
            return previous.count + item.index
        }
        let ordered = items.sorted { position($0) < position($1) }
        let receipts = ordered.map { item in
            let status: Material.Status
            if let old = prior[item.key] {
                status = old.1 == item.digest ? .unchanged : .changed
            } else {
                status = .added
            }
            let title = item.section.title
            let label = title.hasPrefix("/") ? URL(fileURLWithPath: title).lastPathComponent : title
            return Material(key: item.key, label: PointTaskEvent.excerpt(label),
                            fingerprint: item.digest, status: status)
        }
        return (ordered, receipts + missing(previous, present: Set(items.map(\.key))))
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
