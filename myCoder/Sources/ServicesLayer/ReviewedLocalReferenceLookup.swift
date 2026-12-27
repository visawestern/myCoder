import Foundation
import MyCoderCore
import MyCoderStorage

/// The deliberately narrow first local-reference profile. Applicability is
/// an independently reviewed editorial task/stack match, NOT installed-version
/// compatibility or a runtime verification. Matches are explicit
/// benign local development tasks discussed in independently reviewed own guides.
/// This is not a general intent classifier. All other requests retain their
/// existing behavior; no text outside the exact current request is read here.
package enum ReviewedLocalReferenceTopic: Sendable {
    case syntheticLabelWrapping, localStaticHTML, localModelRoundTrip

    /// - Input: exact visible current human request and task mode.
    /// - Output: an explicitly recognized supported local reference topic or nil.
    /// - What: refuses paraphrases, appended directives, hidden instructions and ordinary mode.
    /// - Dependencies: finite, editorially reviewed exact task phrases.
    package static func match(_ prompt: String, mode: ContextMode) -> Self? {
        guard mode == .pointContext || mode == .orchestrator else { return nil }
        switch Data(prompt.utf8) {
        case Data("Check the wrapping of two synthetic ordinary labels.".utf8),
             Data("Проверь перенос двух синтетических текстовых меток SwiftUI.".utf8):
            return .syntheticLabelWrapping
        case Data("Review the structure of a local static HTML fixture.".utf8),
             Data("Проверь структуру локального статического HTML-примера.".utf8):
            return .localStaticHTML
        case Data("Review the local 3D model export and reimport checklist.".utf8),
             Data("Проверь чеклист локального экспорта и повторного импорта 3D-модели.".utf8):
            return .localModelRoundTrip
        default: return nil
        }
    }

    /// - Input: the supported exact task topic.
    /// - Output: a narrow literal local search query.
    /// - What: never passes the arbitrary user request or previous dialogue to FTS.
    /// - Dependencies: bounded Storage metadata query constructor.
    package var query: VersionedSkillSearchQuery? {
        switch self {
        case .syntheticLabelWrapping:
            .init(text: "swiftui", tag: "line-wrapping", stack: "swiftui", limit: 5)
        case .localStaticHTML:
            .init(text: "html", tag: "static-content", stack: "static-html", limit: 5)
        case .localModelRoundTrip:
            .init(text: "3d", tag: "geometry-verification", stack: "gltf", limit: 5)
        }
    }

    /// - Input: metadata from the exact current catalog result.
    /// - Output: true only for the independently reviewed own seed edition.
    /// - What: a newly imported or changed edition cannot inherit the match.
    /// - Dependencies: pinned guide ID, source identity, version and body digest.
    package func matchesEdition(_ edition: PointSkillRecommendationProjection.Edition) -> Bool {
        let expected: (String, String, String)
        switch self {
        case .syntheticLabelWrapping:
            expected = ("manual-swiftui-macos-line-wrapping",
                "sha256:4e4387ca98910b3f8f65792af54232cdda3e787b387266f64b58b684d6c55c2c",
                "afbbcf367b5edcb4ca7d819d5b6409e2a9e6417bc5d8ac6890b106a94bffc622")
        case .localStaticHTML:
            expected = ("manual-static-html-source-reading",
                "sha256:b88c8d200f3135235ebbc02a147e4da3ab27729ac8647423e024f72748a91944",
                "c8da3529dd76305b02fa0979396ad9ee7d00a1b7a78364bec20c5c8814388a77")
        case .localModelRoundTrip:
            expected = ("manual-3d-model-workflow",
                "sha256:268be0bd5f974315f9c53aa387b07973819b8c872c9e4f88ffe85e031fef084f",
                "0ac1f13c9dbe6d43571c17f27792563b7c49d7a374413aafa9f5f5acf48c03e5")
        }
        let locator = "myCoder/Sources/Storage/Resources/Catalog/agent_resource_catalog.json#manualReferences[id=\(expected.0)]"
        return edition.guideID.utf8.elementsEqual(expected.0.utf8)
            && edition.versionLabel.utf8.elementsEqual("1.0".utf8)
            && edition.sourceOrigin.utf8.elementsEqual("github:visawestern/myCoder".utf8)
            && edition.sourceLocator.utf8.elementsEqual(locator.utf8)
            && edition.sourceRevision.utf8.elementsEqual(expected.1.utf8)
            && edition.bodySHA256.utf8.elementsEqual(expected.2.utf8)
    }
    /// - Input: one exact current editorial note receipt on the pinned own edition.
    /// - Output: true only for the separately reviewed initial seed note bytes.
    /// - What: a changed or user-imported editorial head is a passive suggestion
    ///   only; no new text can inherit approval from an edition digest.
    /// - Dependencies: the exact approved editorial UUID, source, review time and note digest.
    package func matchesApprovedReferenceNote(_ note: VersionedSkillReferenceNoteRead) -> Bool {
        let expected: (String, String)
        switch self {
        case .syntheticLabelWrapping:
            expected = ("C1119FF6-A3AA-5D62-8B76-0C725DB48791",
                        "5d5567d9edb1386f367269c759227bafd93566eb22124b8f5db9afd26710bae0")
        case .localStaticHTML:
            expected = ("B992BCAD-4625-5CFC-8A37-7BA4D5D76961",
                        "cba1c59c7701d36ecfa0d4e800f8029b506382161a0b0fcb3f9df6d4fff81f68")
        case .localModelRoundTrip:
            expected = ("A1F8F7B5-F900-5401-8374-DD2CFF3088C3",
                        "3dbeea37574d171b7fccf0f0ce8b4f6f293b9a4bee277554c7c28c501266a1e9")
        }
        let source = "myCoder/Sources/Storage/Resources/Catalog/versioned_manual_skill_reference_seed.json#editorialID=" + expected.0
        return note.noteID > 0 && note.editorialID.uuidString.utf8.elementsEqual(expected.0.utf8)
            && note.editorialSource.utf8.elementsEqual(source.utf8)
            && note.reviewerDeclared.utf8.elementsEqual("OpenAI Dot (editorial review)".utf8)
            && note.reviewedAt == Date(timeIntervalSince1970: 1_798_393_260)
            && note.noteSHA256.utf8.elementsEqual(expected.1.utf8)
            && PointSkillRecommendationProjection.digest(note.text).utf8.elementsEqual(expected.1.utf8)
            && VersionedSkillReferenceValidation.validApprovedNoteText(note.text, expectedSHA256: expected.1)
    }
}

/// Metadata and separately approved local notes ONLY. No active execution,
/// prompt mutation or tool/model/provider invocation in this source.
@MainActor
package enum ReviewedLocalReferenceLookup {
    private typealias Projection = PointSkillRecommendationProjection

    /// - Input: a captured exact request owner, literal current human prompt,
    ///   storage generation/revision, and a live owner validator.
    /// - Output: passive recommendation facts for only this still-current request.
    /// - What: local indexed metadata read, then at most three exact editor-note reads;
    ///   exclusions and stale checks occur before note reads. Never reads imported body.
    /// - Dependencies: local SQLite search, editorial reference heads and current owner.
    package static func lookup(prompt: String, captured: PointSkillRecommendationProjection.Owner,
        database: DatabaseManager, current: () -> PointSkillRecommendationProjection.Owner?,
        exclusions: PointSkillRecommendationProjection.Exclusions? = nil)
        throws -> PointSkillRecommendationProjection.Result? {
        guard captured.matchesPrompt(prompt),
              let topic = ReviewedLocalReferenceTopic.match(prompt, mode: captured.mode),
              let query = topic.query,
              captured == current(), exclusions.map({ $0.owner == captured }) ?? true,
              (exclusions?.editions.count ?? 0) <= Projection.maximumCandidates,
              database.startupReadReceipt == captured.generation,
              try database.readCurrentVersionedSkillCatalogRevision(expectedGeneration: captured.generation)
                    == captured.catalogRevision else { return nil }
        guard let page = try database.searchVersionedSkills(query, expectedGeneration: captured.generation),
              captured == current(), page.query == query, page.generation == captured.generation,
              page.catalogRevision == captured.catalogRevision else { return nil }
        let candidates: [Projection.Candidate] = page.hits.enumerated().map { position, hit in
            let known = Projection.Edition(hit: hit).map(topic.matchesEdition) ?? false
            return .init(hit: hit, position: position,
                         compatibility: known ? .matched : .unknown, reason: .taskAndStack)
        }
        let scored = Projection.ScoredBatch(owner: captured, searchGeneration: page.generation,
            searchCatalogRevision: page.catalogRevision, candidates: candidates)
        guard let shortlist = Projection.project(captured: captured, current: current(), scored: scored,
                                                  reviewedNotes: [], exclusions: exclusions) else { return nil }
        var notes: [VersionedSkillReferenceNoteRead] = []
        for item in shortlist.recommendations {
            guard notes.count < Projection.maximumReferenceNotes else { break }
            guard item.disposition == .metadataOnly, topic.matchesEdition(item.edition) else { continue }
            guard captured == current(), database.startupReadReceipt == captured.generation,
                  try database.readCurrentVersionedSkillCatalogRevision(expectedGeneration: captured.generation)
                    == captured.catalogRevision else { return nil }
            let edition = item.edition
            let target = VersionedSkillReferenceTarget(editionID: edition.editionID, guideID: edition.guideID,
                versionLabel: edition.versionLabel, sourceOrigin: edition.sourceOrigin,
                sourceLocator: edition.sourceLocator, sourceRevision: edition.sourceRevision,
                bodySHA256: edition.bodySHA256)
            if let note = try database.readCurrentReviewedSkillReferenceNote(target: target,
                expectedGeneration: captured.generation, expectedCatalogRevision: captured.catalogRevision) {
                guard captured == current(), note.generation == captured.generation,
                      note.catalogRevision == captured.catalogRevision, note.target == target else { return nil }
                if topic.matchesApprovedReferenceNote(note) { notes.append(note) }
            }
        }
        guard captured == current(), database.startupReadReceipt == captured.generation,
              try database.readCurrentVersionedSkillCatalogRevision(expectedGeneration: captured.generation)
                == captured.catalogRevision else { return nil }
        return Projection.project(captured: captured, current: current(), scored: scored,
                                  reviewedNotes: notes, exclusions: exclusions)
    }
}
