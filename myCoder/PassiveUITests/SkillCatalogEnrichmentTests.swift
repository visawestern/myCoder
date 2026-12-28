import CryptoKit
import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@Suite("Skill reference coverage and edition-specific compatibility")
struct SkillCatalogEnrichmentTests {
    @Test("Each shipped example has one dated check for its exact source and edition")
    func boundChecks() throws {
        let bundle = AgentResourceCatalog.catalogBundle
        let doc = try #require(SkillCatalogReferenceBundleLogic.read(bundle))
        let source = try #require(bundle.url(forResource: "agent_resource_catalog", withExtension: "json"))
        let inventory = SkillCatalogManualInventory(skills: doc.skills, manualReferences: doc.manualReferences,
                                                   skillGuides: doc.skillGuides, checks: doc.checks)
        let cards = inventory.page(for: .init()).cards
        #expect(doc.checks.count == 61)
        #expect(cards.count == 61)
        #expect(cards.allSatisfy { $0.localCheck != nil })
        #expect(doc.checks.filter { $0.sourceSHA256 != nil }.count == 52)
        #expect(doc.checks.allSatisfy { !$0.scope.isEmpty && !$0.evidence.isEmpty && !$0.result.isEmpty })
        let absent = SkillCatalogManualInventory(skills: doc.skills, skillGuides: doc.skillGuides)
        #expect(absent.page(for: .init()).cards.allSatisfy { $0.localCheck == nil })
        #expect(SkillCatalogLocalCheck.read(beside: source, catalog: Data("changed".utf8)).isEmpty)
    }

    @Test("Each shipped skill has its own attached guide. Exact IDs, versions and sources survive the join")
    func bundledGuideCoverage() throws {
        let doc = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        let active = try AgentResourceCatalog.loadBundled(bundle: AgentResourceCatalog.catalogBundle)
        #expect(doc.catalog == active)
        let inventory = inventory(doc)
        let page = inventory.page(for: .init())
        let skills = page.cards.filter { $0.manualReference == nil }
        #expect(skills.count == 52 && inventory.catalogEntryCount == 52 && inventory.manualReferenceCount == 9)
        #expect(page.cards.count == 61 && inventory.invalidCount == 0)
        #expect(skills.map(\.id) == active.skills.map(\.id))
        var examples: Set<String> = []
        var limits: Set<String> = []
        var checks: Set<String> = []
        for (card, source) in zip(skills, active.skills) {
            let note = try #require(card.catalogGuide)
            let origin = try #require(note.supplement)
            #expect(note.guideID == source.id && note.author == "OpenAI Codex")
            #expect(card.provenance.version == source.version && card.provenance.declaredSource == source.sourceRepo)
            #expect(origin.source.contains("skillGuides") && origin.review.source.contains("bundledGuideCoverage"))
            #expect(origin.review.recordedAt >= origin.editedAt && note.editedAt == origin.editedAt)
            #expect(!note.stackTags.isEmpty && !note.taskTags.isEmpty && note.stackSupport.evidence == nil)
            guard case .recorded(let fields) = note.guideSections else {
                Issue.record("No usable guidance for \(source.id)")
                continue
            }
            examples.insert(fields.example)
            limits.formUnion(fields.limitations)
            checks.formUnion(fields.qualityChecks)
        }
        #expect(examples.count == 52 && limits.count >= 52 && checks.count >= 52)
        #expect(page.cards.allSatisfy { $0.guide?.stackSupport.evidence == nil })
    }

    @Test("Only the actual declared version ranges are shown; none certifies compatibility")
    func declaresLiteralStackRanges() throws {
        let doc = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        let cards = inventory(doc).page(for: .init()).cards
        let swiftID = "manual-reference:manual-swift-architecture-planning@1.1"
        let expected = [
            "mcp-builder": "node>=18",
            "remotion-video": "node>=18",
            swiftID: "Только пример myCoder (Package.swift): swift-tools-version: 6.0; минимальная цель macOS 26.0"
        ]
        #expect(cards.count == 61)
        let declared = cards.reduce(into: [String: String]()) { result, card in
            if let range = card.guide?.stackSupport.range { result[card.id] = range }
        }
        #expect(declared == expected)
        for card in cards {
            let support = try #require(card.guide?.stackSupport)
            #expect(support.evidence == nil)
            for language in AppLanguage.allCases {
                let labels = SkillCatalogEvidenceLabels.localized(language)
                let unknown = AppLocalization.string(.locSkillCatalogNotRecorded, language: language)
                #expect(support.lines(language: language) == [
                    labels.range + ": " + (expected[card.id] ?? unknown), labels.unknown
                ])
            }
        }

        // These two ranges duplicate literal dependency declarations,
        // not facts inferred from the guide's tags or example.
        for id in ["mcp-builder", "remotion-video"] {
            let source = try #require(doc.skills.first { $0.id == id })
            #expect(source.dependencies?.contains("node>=18") == true)
        }
        let swift = try #require(cards.first { $0.id == swiftID })
        #expect(swift.provenance.declaredSource?.contains("cabeb37a52abdcfe0c698e89fd20fca8b67cb999") == true)
        let requirements = try #require(swift.provenance.declaredRequirements)
        #expect(requirements.contains("Для примера myCoder: swift-tools-version: 6.0 (декларация Package.swift)"))
        #expect(requirements.contains("Минимальная цель примера: macOS 26.0 (декларация Package.swift)"))
        let prior = try #require(cards.first { $0.id == "manual-reference:manual-swift-architecture-planning@1.0" })
        #expect(prior.manualReference?.stackSupport.range == nil)
    }

    @Test("Bundled debugging source mismatch is reported without relabelling or verifying the source")
    func bundledDebuggingSourceMismatch() throws {
        let bundle = AgentResourceCatalog.catalogBundle
        let doc = try #require(SkillCatalogReferenceBundleLogic.read(bundle))
        let operational = try AgentResourceCatalog.loadBundled(bundle: bundle)
        #expect(doc.catalog == operational)
        let source = try #require(operational.skills.first { $0.id == "systematic-debugging" })
        #expect(source == CatalogSkillItem(
            id: "systematic-debugging", name: "Systematic Debugging",
            description: "Structured debugging workflow before proposing fixes for bugs and test failures.",
            category: "Quality", bundlePath: "skill-systematic-debugging.md",
            version: "1.0.0", sourceRepo: "mimo-macos"
        ))
        let url = try #require(bundle.url(forResource: "skill-systematic-debugging", withExtension: "md")
            ?? bundle.url(forResource: "skill-systematic-debugging", withExtension: "md", subdirectory: "Catalog"))
        let bytes = try Data(contentsOf: url)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "7dee67b4af6bdccc7a914ca34533184d64592d0f5b23aeae631538168db14994")
        let markdown = try #require(String(data: bytes, encoding: .utf8))
        #expect(markdown.hasPrefix("---\nname: test-driven-development\n"))
        #expect(markdown.contains("\n# Test-Driven Development (TDD)\n"))

        let cards = inventory(doc).page(for: .init()).cards
        let card = try #require(cards.first { $0.id == source.id })
        let guide = try #require(card.catalogGuide)
        let limitation = "The bundled source file declares test-driven-development, not systematic-debugging. The original systematic-debugging source is unverified."
        guard case .recorded(let fields) = guide.guideSections else {
            Issue.record("Missing declared source limitation")
            return
        }
        #expect(fields.limitations == ["A timing coincidence alone does not identify the cause.", limitation])
        #expect(fields.fixtureObservation == nil && guide.stackSupport.range == nil && guide.stackSupport.evidence == nil)
        for language in AppLanguage.allCases {
            let labels = SkillCatalogManualGuideSectionLabels.localized(language)
            let lines = SkillCatalogManualGuideSectionsDisplay.lines(guide.guideSections, language: language)
            #expect(lines.first == labels.limitations + ":\n• A timing coincidence alone does not identify the cause.\n• " + limitation)
        }
        let matching = cards.filter {
            guard case .recorded(let details)? = $0.guide?.guideSections else { return false }
            return details.limitations.contains(limitation)
        }
        #expect(matching.map(\.id) == [source.id] && cards.count == 61)
    }

    @Test("Every attached author is separately labelled from the unrecorded original author")
    func separatesAuthorScopes() throws {
        let doc = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        let cards = inventory(doc).page(for: .init()).cards
        let active = cards.filter { $0.manualReference == nil }
        let manual = cards.filter { $0.manualReference != nil }
        #expect(active.count == 52 && manual.count == 9)
        for card in active {
            let guide = try #require(card.catalogGuide)
            #expect(SkillCatalogReferenceMetadataDisplay.originalSkillAuthor(card, language: .english)
                    == "Original skill author: Not recorded")
            #expect(SkillCatalogReferenceMetadataDisplay.guideAuthor(guide, language: .english)
                    == "Guide author: OpenAI Codex")
            #expect(SkillCatalogReferenceMetadataDisplay.originalSkillAuthor(card, language: .russian)
                    == "Автор исходного навыка: Не указано")
            #expect(SkillCatalogReferenceMetadataDisplay.guideAuthor(guide, language: .russian)
                    == "Автор справки: OpenAI Codex")
            for language in AppLanguage.allCases {
                let labels = SkillCatalogEvidenceLabels.localized(language)
                let unknown = AppLocalization.string(.locSkillCatalogNotRecorded, language: language)
                let original = SkillCatalogReferenceMetadataDisplay.originalSkillAuthor(card, language: language)
                let annotation = SkillCatalogReferenceMetadataDisplay.guideAuthor(guide, language: language)
                #expect(!labels.originalSkillAuthor.isEmpty && !labels.guideAuthor.isEmpty)
                #expect(labels.originalSkillAuthor != labels.guideAuthor)
                #expect(original == labels.originalSkillAuthor + ": " + unknown)
                #expect(annotation == labels.guideAuthor + ": OpenAI Codex")
            }
        }
        for card in manual {
            let guide = try #require(card.manualReference)
            #expect(SkillCatalogReferenceMetadataDisplay.originalSkillAuthor(card, language: .english) == nil)
            #expect(SkillCatalogReferenceMetadataDisplay.guideAuthor(guide, language: .english)
                    == "Declared author: OpenAI Dot")
        }
        // The source author is still unrecorded if the optional local note
        // is missing or rejected; no annotation is needed to show this fact.
        let unannotated = SkillCatalogManualInventory(skills: doc.skills).page(for: .init()).cards
        #expect(unannotated.count == 52 && unannotated.allSatisfy { $0.catalogGuide == nil })
        #expect(unannotated.allSatisfy {
            SkillCatalogReferenceMetadataDisplay.originalSkillAuthor($0, language: .english)
                == "Original skill author: Not recorded"
        })
    }

    @Test("Skill annotations are searchable, collapsible and never replace the original skill history")
    func searchesBoundGuide() throws {
        let doc = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        var state = SkillCatalogManualBrowseState(inventory: inventory(doc))
        state.setStack("remotion")
        state.setTask("video-composition")
        state.setQuery("90 frames")
        #expect(state.page.cards.map(\.id) == ["remotion-video"])
        let current = state.revision
        state.toggleManualDetail(cardID: "remotion-video", presentedRevision: current)
        #expect(state.expandedManualID == "remotion-video" && state.comparisonPresentation == nil)
        state.setStack("pdf")
        state.toggleManualDetail(cardID: "remotion-video", presentedRevision: current)
        #expect(state.page.cards.isEmpty && state.expandedManualID == nil)
        state = SkillCatalogManualBrowseState(inventory: inventory(doc))
        let active = try #require(state.page.cards.first { $0.id == "verification-before-completion" })
        #expect(active.catalogGuide != nil && !active.referenceArchive.versions.isEmpty)
        state.setStack("swiftui")
        state.setVersionFilter(.declared("1.0"))
        #expect(state.page.cards.map(\.id) == ["manual-reference:manual-swiftui-macos-line-wrapping@1.0"])
    }

    @Test("Unmatched notes, duplicate IDs and stale editorial checks cannot annotate live resources")
    func invalidAssociations() throws {
        let doc = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        let url = try #require(AgentResourceCatalog.catalogBundle.url(forResource: "agent_resource_catalog",
            withExtension: "json") ?? AgentResourceCatalog.catalogBundle.url(
                forResource: "agent_resource_catalog", withExtension: "json", subdirectory: "Catalog"))
        let file = try Data(contentsOf: url)
        var json = try #require(JSONSerialization.jsonObject(with: file) as? [String: Any])
        var notes = try #require(json["skillGuides"] as? [String: Any])
        var rows = try #require(notes["cards"] as? [[String: Any]])
        try #require(rows.count >= 4)
        rows[0]["version"] = "stale"
        rows[1]["source"] = "changed"
        rows.append(rows[2])
        notes["cards"] = rows
        json["skillGuides"] = notes
        let changed = try SkillCatalogReferenceDocument.decode(JSONSerialization.data(withJSONObject: json))
        let cards = inventory(changed).page(for: .init()).cards
        #expect(changed.catalog == doc.catalog && cards.count == 61)
        #expect(cards.prefix(3).allSatisfy { $0.catalogGuide == nil } && cards[3].catalogGuide != nil)
        var origin = try #require(notes["origin"] as? [String: Any])
        origin["editedAt"] = "2030-01-01"
        notes["origin"] = origin
        json["skillGuides"] = notes
        let stale = try SkillCatalogReferenceDocument.decode(JSONSerialization.data(withJSONObject: json))
        #expect(inventory(stale).page(for: .init()).cards.allSatisfy { $0.catalogGuide == nil })
        #expect(stale.catalog == doc.catalog)
    }

    @Test("Only the dated scope of the selected edition qualifies. Unknown and obsolete states remain separate")
    func compareProofs() throws {
        let rows = [edition("8.0"), edition("9.0", decision: nil), edition("7.0", decision: "obsolete")]
        var state = SkillCatalogManualBrowseState(inventory: try inventory(rows))
        state.setStack("macos")
        state.setQuery("WrapProbe")
        state.setVersionFilter(.declared("9.0"))
        let anchor = try #require(state.page.cards.first)
        state.toggleManualDetail(cardID: anchor.id, presentedRevision: state.revision)
        let initial = try #require(state.comparisonPresentation)
        #expect(initial.totalOptions == 2 && initial.anchor.manualReference?.stackSupport.evidence == nil)
        let prior = try #require(initial.options.first)
        state.applyManualComparison(.choose(prior.id), presented: initial.receipt)
        let pair = try #require(state.comparisonPresentation)
        let observed = try #require(pair.second?.manualReference?.stackSupport)
        #expect(observed.lines(language: .english) == [
            "Declared stack versions: macOS 14.0", "Verified for this stack · 2026-12-21",
            "QA record 8.0", "Last character visible"
        ])
        let unknown = try #require(pair.anchor.manualReference?.stackSupport)
        #expect(unknown.lines(language: .english) == ["Declared stack versions: macOS 15.0", "Compatibility unverified"])
        #expect(unknown.lines(language: .russian).last == "Совместимость не установлена")
        let old = try #require(pair.options.last)
        state.applyManualComparison(.choose(old.id), presented: pair.receipt)
        let dated = try #require(state.comparisonPresentation?.second?.manualReference?.stackSupport)
        #expect(dated.evidence?.decision == .obsolete && dated.lines(language: .english)[1].contains("Outdated"))
        state.applyManualComparison(.choose(prior.id), presented: pair.receipt)
        #expect(state.comparisonPresentation?.second?.id == old.id)
        state.setStack("web")
        #expect(state.page.cards.isEmpty && state.comparisonPresentation == nil)
    }

    @Test("Five thousand neighbouring cards do not pollute platform, version or static versus dynamic selection")
    func largeDisplayInventory() throws {
        let doc = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        guard case .recorded(let bundled) = doc.manualReferences else {
            Issue.record("Missing shipped references")
            return
        }
        var rows = [edition("8.0"), edition("9.0", decision: nil), edition("7.0", decision: "obsolete")]
        for index in 0..<5_000 {
            rows.append([
                "id": "manual-sample-\(index)", "version": "1.0", "category": "Sample", "name": "Sample \(index)",
                "description": "Fixed pagination example", "stackTags": ["sample"], "taskTags": ["pagination"]
            ])
        }
        let object: [String: Any] = [
            "version": 1, "updatedAt": "2026-12-20", "skills": [], "mcpServers": [], "manualReferences": rows
        ]
        let input = try SkillCatalogReferenceDocument.decode(JSONSerialization.data(withJSONObject: object))
        guard case .recorded(let samples) = input.manualReferences else {
            Issue.record("Fixture decoding failed")
            return
        }
        let display = SkillCatalogManualInventory(skills: doc.skills, manualReferences: .recorded(bundled + samples),
                                                  skillGuides: doc.skillGuides)
        var state = SkillCatalogManualBrowseState(inventory: display)
        #expect(state.page.totalMatches == 5_064 && state.page.cards.count == 100 && state.page.pageCount == 51)
        let first = state.revision
        state.selectPage(50, presentedRevision: first)
        #expect(state.page.cards.count == 64 && state.page.lastDisplayed == 5_064)
        state.setStack("macos")
        state.setQuery("swiftui WrapProbe")
        #expect(state.page.totalMatches == 3 && state.page.firstDisplayed == 1)
        state.setVersionFilter(.declared("9.0"))
        state.selectPage(50, presentedRevision: first)
        #expect(state.page.cards.map(\.id) == ["manual-reference:manual-qa-wrap@9.0"])
        state.setQuery("")
        state.setVersionFilter(.declared("1.0"))
        state.setStack("static-html")
        #expect(state.page.cards.map(\.id) == ["manual-reference:manual-static-html-source-reading@1.0"])
        state.setTask("dynamic-content")
        #expect(state.page.cards.isEmpty)
        state.setStack("pwa")
        #expect(state.page.cards.map(\.id) == ["manual-reference:manual-pwa-render-planning@1.0"])
    }

    @Test("Foreign, stale, blank or malformed evidence cannot produce a positive status")
    func refusesInvalidEvidence() throws {
        let rows = [
            edition("1.0", evidence: ["version": "4.0"]), edition("2.0", evidence: ["guideID": "manual-other"]),
            edition("3.0", evidence: ["range": "macOS 15.0"]), edition("4.0", date: "2026-02-29"),
            edition("5.0", date: "2025-01-02"), edition("6.0", decision: "invalid"),
            edition("7.0", evidence: ["observation": ["recordedAt": "2026-12-22", "source": " ", "outcome": "Claim"]])
        ]
        let cards = try inventory(rows).page(for: .init()).cards
        #expect(cards.count == 7)
        for card in cards {
            let guide = try #require(card.manualReference)
            #expect(guide.stackSupport.evidence == nil)
            for language in AppLanguage.allCases {
                let labels = SkillCatalogEvidenceLabels.localized(language)
                #expect(guide.stackSupport.lines(language: language).last == labels.unknown)
                #expect(Set([labels.verified, labels.obsolete, labels.unknown]).count == 3)
            }
        }
    }

    private func inventory(_ doc: SkillCatalogReferenceDocument) -> SkillCatalogManualInventory {
        .init(skills: doc.skills, updatedAt: doc.updatedAt, referenceHistory: doc.referenceHistory,
              manualReferences: doc.manualReferences, skillGuides: doc.skillGuides)
    }

    private func inventory(_ rows: [[String: Any]]) throws -> SkillCatalogManualInventory {
        let json: [String: Any] = [
            "version": 1, "updatedAt": "2026-01-01", "skills": [], "mcpServers": [], "manualReferences": rows
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        return inventory(try SkillCatalogReferenceDocument.decode(data))
    }

    private func edition(_ version: String, decision: String? = "verified", date: String = "2026-12-21",
                         evidence: [String: Any] = [:]) -> [String: Any] {
        let scope = version == "9.0" ? "macOS 15.0" : "macOS 14.0"
        var support: [String: Any] = ["range": scope]
        if let decision {
            var claim: [String: Any] = [
                "guideID": "manual-qa-wrap", "version": version, "range": scope, "decision": decision,
                "observation": ["recordedAt": date, "source": "QA record \(version)", "outcome": "Last character visible"]
            ]
            claim.merge(evidence) { _, new in new }
            support["evidence"] = claim
        }
        return [
            "id": "manual-qa-wrap", "version": version, "category": "QA", "name": "WrapProbe",
            "description": "A two-line label", "stackTags": ["macos", "swiftui"], "taskTags": ["line-wrapping"],
            "author": "QA", "source": "Local guide", "editedAt": "2026-12-20",
            "guideSections": ["qualityChecks": ["Inspect the last line"], "limitations": ["One width only"],
                              "example": "Narrow label", "stackSupport": support] as [String: Any]
        ]
    }
}
