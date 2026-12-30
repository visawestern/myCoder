import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Point material exact repeated-title order")
struct PointMaterialStableOrderTests {
    private let repeated = "Synthetic evidence"
    private let query = "ONLY_CURRENT_AUTHORED_QUERY"

    /// - Input: current synthetic sections and optional prior material references.
    /// - Output: actual current-only pack and canonical comparison receipts.
    /// - What: run the production 8-worker preparation and renderer, no provider.
    /// - Dependencies: PointMaterialPreparation and existing context pack.
    private func current(_ sections: [ContextSection], previous: [PointRequestSnapshot.Material] = []) async
        -> PointMaterialPreparation.Result {
        let input = [ContextSection(title: "Запрос", body: query),
                     ContextSection(title: "История чата", body: "OLD_HISTORY_NEVER_SEND")] + sections
        let pack = CompiledContextPack(sections: input, citations: [], unknowns: [],
            manifest: .init(included: [], dropped: [], considered: 0), estimatedTokens: 0,
            text: "ONLY_SYNTHETIC_INPUT", memoryIDs: [], ledgerSummary: nil, planStatus: nil,
            systemPrompt: "System", language: .english)
        return await PointMaterialPreparation.prepare(.init(modelText: pack.text, pack: pack, status: .compiled),
            previous: previous, workers: 8)
    }

    @Test("Reordered duplicate titles retain original untouched prefix before changed/new material")
    func reorderedDuplicates() async throws {
        let a = ContextSection(title: repeated, body: "BODY_ALPHA")
        let b = ContextSection(title: repeated, body: "BODY_BETA")
        let other = ContextSection(title: "Other evidence", body: "BODY_GAMMA")
        let initial = await current([a, b, other])
        let addition = ContextSection(title: repeated, body: "BODY_NEW")
        let next = await current([b, a, addition, other], previous: initial.materials)
        #expect(initial.materials.count == 3)
        #expect(next.materials.map(\.status) == [.unchanged, .unchanged, .unchanged, .added])
        #expect(Array(next.materials.prefix(3)).map(\.key) == initial.materials.map(\.key))
        let pack = try #require(next.preparation.pack)
        #expect(pack.sections.filter { $0.title != "Запрос" } == [a, b, other, addition])
        #expect(next.preparation.onlyCurrentRequest)
        #expect(!next.preparation.modelText.contains("OLD_HISTORY_NEVER_SEND"))
        #expect(next.preparation.modelText.hasSuffix(query))
        #expect(next.preparation.modelText.hasPrefix(initial.preparation.modelText.components(separatedBy: "\n\n## Request").first ?? "INVALID"))
    }

    @Test("Removed and reintroduced identical titles keep surviving key and never restore missing bytes")
    func removalAndAddition() async throws {
        let a = ContextSection(title: repeated, body: "OLD_ALPHA_ONLY")
        let b = ContextSection(title: repeated, body: "RETAINED_BETA")
        let c = ContextSection(title: repeated, body: "NEW_GAMMA_ONLY")
        let initial = await current([a, b])
        let removed = await current([b], previous: initial.materials)
        #expect(removed.materials.map(\.status) == [.unchanged, .missing])
        #expect(removed.materials.first?.key == initial.materials.last?.key)
        #expect(removed.materials.last?.fingerprint == "")
        #expect(!removed.preparation.modelText.contains(a.body))
        let next = await current([b, c], previous: removed.materials)
        #expect(next.materials.map(\.status) == [.unchanged, .added])
        #expect(next.materials.first?.key == initial.materials.last?.key)
        #expect(Set(next.materials.map(\.key)).count == 2)
        let pack = try #require(next.preparation.pack)
        #expect(pack.sections.filter { $0.title != "Запрос" } == [b, c])
        #expect(!next.preparation.modelText.contains(a.body))
        #expect(next.preparation.modelText.hasSuffix(query))
    }

    @Test("Overflow cannot displace a persisted duplicate-title ordinal or break the next unchanged prefix")
    func boundedReceiptUnderChurn() async throws {
        let retained = (1...95).map { ContextSection(title: repeated, body: "FIXTURE_\($0)") }
        let early = ContextSection(title: repeated, body: "EARLY_NEW_BODY")
        let overflow = ContextSection(title: repeated, body: "NEVER_RESTORE_OVERFLOW")
        let first = await current(retained)
        let shuffled = [early] + Array(retained.dropLast()) + [overflow, retained[94]]
        let second = await current(shuffled, previous: first.materials)
        let receipt = PointRequestSnapshot(requestID: "second", userID: "u", assistantID: "a",
            mode: .pointContext, recordedAt: Date(), sessionID: "fixture", projectRoot: "", prompt: query,
            materials: second.materials, sources: [], omitted: 0)
        #expect(receipt.materials.count == 96)
        #expect(receipt.omitted == 1)
        #expect(receipt.materials.last?.key == PointRequestSnapshot.digest(repeated + "\0" + "96"))
        #expect(receipt.materials.last?.fingerprint == PointRequestSnapshot.digest(early.body))

        let newest = ContextSection(title: repeated, body: "NEWEST_MATERIAL")
        let third = await current([newest, early] + Array(retained.reversed()), previous: receipt.materials)
        #expect(third.materials.count == 97)
        #expect(third.materials.prefix(96).allSatisfy { $0.status == .unchanged })
        #expect(Array(third.materials.prefix(96).map(\.key)) == receipt.materials.map(\.key))
        let pack = try #require(third.preparation.pack)
        #expect(pack.sections.filter { $0.title != "Запрос" } == retained + [early, newest])
        #expect(third.preparation.onlyCurrentRequest)
        #expect(!third.preparation.modelText.contains(overflow.body))
        #expect(!third.preparation.modelText.contains("OLD_HISTORY_NEVER_SEND"))
        #expect(third.preparation.modelText.hasSuffix(query))
    }

    @Test("Repeated identical fingerprints consume previous occurrence keys at most once")
    func duplicateFingerprintMultiplicity() async throws {
        let a = ContextSection(title: repeated, body: "DUPLICATE_BODY")
        let b = ContextSection(title: repeated, body: "DISTINCT_BODY")
        let first = await current([a, a, b])
        let next = await current([b, a, a], previous: first.materials)
        #expect(next.materials.map(\.status) == [.unchanged, .unchanged, .unchanged])
        #expect(next.materials.map(\.key) == first.materials.map(\.key))
        #expect(Set(next.materials.map(\.key)).count == 3)
        let pack = try #require(next.preparation.pack)
        #expect(pack.sections.filter { $0.title != "Запрос" } == [a, a, b])
        #expect(next.preparation.modelText.hasSuffix(query))
    }

    @Test("Malformed repeated prior key cannot supply an inherited order")
    func ambiguousPriorOrder() async throws {
        let a = ContextSection(title: repeated, body: "BODY_ALPHA")
        let b = ContextSection(title: repeated, body: "BODY_BETA")
        let first = await current([a, b])
        let ambiguous = [first.materials[0], first.materials[0]]
        let next = await current([b, a], previous: ambiguous)
        #expect(next.materials.map(\.status) == [.added, .added])
        #expect(Set(next.materials.map(\.key)).count == 2)
        let pack = try #require(next.preparation.pack)
        #expect(pack.sections.filter { $0.title != "Запрос" } == [b, a])
        #expect(next.preparation.modelText.hasSuffix(query))
    }

    @Test("Same body under another raw title never inherits prior key or order")
    func exactTitleOnly() async {
        let old = ContextSection(title: "/synthetic/a/file.swift", body: "SAME_LITERAL_BODY")
        let alias = ContextSection(title: "/synthetic/b/file.swift", body: old.body)
        let nfd = ContextSection(title: "e\u{0301}", body: "OTHER_IDENTICAL_BODY")
        let nfc = ContextSection(title: "é", body: nfd.body)
        let initial = await current([old, nfd])
        let next = await current([alias, nfc], previous: initial.materials)
        #expect(next.materials.map(\.status) == [.added, .added, .missing, .missing])
        #expect(Set(next.materials.prefix(2).map(\.key)).isDisjoint(with: Set(initial.materials.map(\.key))))
        #expect(next.materials.prefix(2).map(\.fingerprint) == initial.materials.map(\.fingerprint))
        #expect(next.preparation.modelText.hasSuffix(query))
    }
}
