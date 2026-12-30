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
    case renderedPWA, animationTiming, swiftModules, rustModules, reactComponents

    /// - Input: exact visible current human request and task mode.
    /// - Output: an explicitly recognized supported local reference topic or nil.
    /// - What: recognize approved cases and bounded stack plus task combinations.
    /// - Dependencies: reviewed task phrases and literal local topic matching.
    package static func match(_ prompt: String, mode: ContextMode) -> Self? {
        guard mode == .pointContext || mode == .orchestrator else { return nil }
        guard prompt.utf8.count <= 1_024 else { return nil }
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
        default: return infer(from: prompt)
        }
    }

    /// - Input: the supported exact task topic.
    /// - Output: a narrow literal local search query.
    /// - What: never passes the arbitrary user request or previous dialogue to FTS.
    /// - Dependencies: bounded Storage metadata query constructor.
    package var query: VersionedSkillSearchQuery? {
        switch self {
        case .syntheticLabelWrapping:
            .init(text: "swiftui", tag: "line-wrapping", stack: "swiftui", shelfVisibility: .visible, limit: 5)
        case .localStaticHTML:
            .init(text: "html", tag: "static-content", stack: "static-html", shelfVisibility: .visible, limit: 5)
        case .localModelRoundTrip:
            .init(text: "3d", tag: "geometry-verification", stack: "gltf", shelfVisibility: .visible, limit: 5)
        case .renderedPWA:
            .init(text: "pwa", tag: "dynamic-content", stack: "pwa", shelfVisibility: .visible, limit: 5)
        case .animationTiming:
            .init(text: "animation", tag: "timing-verification", stack: "animation", shelfVisibility: .visible, limit: 5)
        case .swiftModules:
            .init(text: "swift", tag: "module-testing", stack: "swift", shelfVisibility: .visible, limit: 5)
        case .rustModules:
            .init(text: "rust", tag: "module-testing", stack: "rust", shelfVisibility: .visible, limit: 5)
        case .reactComponents:
            .init(text: "react", tag: "component-testing", stack: "react", shelfVisibility: .visible, limit: 5)
        }
    }

    /// - Input: metadata from the exact current catalog result.
    /// - Output: true only for the independently reviewed own seed edition.
    /// - What: a newly imported or changed edition cannot inherit the match.
    /// - Dependencies: pinned guide ID, source identity, version and body digest.
    package func matchesEdition(_ edition: PointSkillRecommendationProjection.Edition) -> Bool {
        let expected = expectedEdition
        let locator = "myCoder/Sources/Storage/Resources/Catalog/agent_resource_catalog.json#manualReferences[id=\(expected.0)]"
        return edition.guideID.utf8.elementsEqual(expected.0.utf8)
            && edition.versionLabel.utf8.elementsEqual(expected.1.utf8)
            && edition.sourceOrigin.utf8.elementsEqual("github:visawestern/myCoder".utf8)
            && edition.sourceLocator.utf8.elementsEqual(locator.utf8)
            && edition.sourceRevision.utf8.elementsEqual(expected.2.utf8)
            && edition.bodySHA256.utf8.elementsEqual(expected.3.utf8)
    }

    /// The exact static first-party edition offered by the draft checkbox,
    /// never a live compatibility or availability claim.
    package var approvedEditionLabel: String {
        let expected = expectedEdition
        return expected.0 + "@" + expected.1 + " · github:visawestern/myCoder"
    }

    private var expectedEdition: (String, String, String, String) {
        let expected: (String, String, String, String)
        switch self {
        case .renderedPWA:
            expected = ("manual-pwa-render-planning", "1.0",
                        "sha256:4692bdc007641b894553e04a0241e91bc2584b28c27b5cb46b6b71d27925db50",
                        "50785a7b99a7a2c074354f451bc23c5602b4d3a40cc411c7c2caaacb0a6ae8ad")
        case .localModelRoundTrip:
            expected = ("manual-3d-model-workflow", "1.0",
                        "sha256:268be0bd5f974315f9c53aa387b07973819b8c872c9e4f88ffe85e031fef084f",
                        "0ac1f13c9dbe6d43571c17f27792563b7c49d7a374413aafa9f5f5acf48c03e5")
        case .animationTiming:
            expected = ("manual-3d-video-workflow", "1.0",
                        "sha256:3772b8477b1ae9b519dc2689117beed6cb9733f20a070dbce40dd699e5969611",
                        "c6e9245699636a3a2182e79077742a625d3bbdf9886a708606b5da8840a5d167")
        case .rustModules:
            expected = ("manual-rust-architecture-planning", "1.0",
                        "sha256:30acebfb985886f6d46157f41841b5b2712947b473223424d1fe0f80a93b57fc",
                        "73f09512e8ef74ab551dbb1cb5f7a4637b059146c68af138048bc80224c2b7fc")
        case .reactComponents:
            expected = ("manual-react-architecture-planning", "1.0",
                        "sha256:812fb7cceb475be0528bdc81cfeef66f4ed4a57a77db7746db2eb21d9580c767",
                        "31c48ea51686632bdfd01e292a7fedb9f12fa59e2a19064ae8d51ad9a5c35e22")
        case .localStaticHTML:
            expected = ("manual-static-html-source-reading", "1.0",
                        "sha256:b88c8d200f3135235ebbc02a147e4da3ab27729ac8647423e024f72748a91944",
                        "c8da3529dd76305b02fa0979396ad9ee7d00a1b7a78364bec20c5c8814388a77")
        case .swiftModules:
            expected = ("manual-swift-architecture-planning", "1.1",
                        "sha256:7305a03c3ba979ec1df544b4a09fd9cfccceb6f2941462fbe757e132700b827c",
                        "1374fb3fef356f0d0502f867961b4a5b5871172243e43d8a3bc1863cf5ffc331")
        case .syntheticLabelWrapping:
            expected = ("manual-swiftui-macos-line-wrapping", "1.0",
                        "sha256:4e4387ca98910b3f8f65792af54232cdda3e787b387266f64b58b684d6c55c2c",
                        "afbbcf367b5edcb4ca7d819d5b6409e2a9e6417bc5d8ac6890b106a94bffc622")
        }
        return expected
    }
    /// - Input: one exact current editorial note receipt on the pinned own edition.
    /// - Output: true only for the separately reviewed initial seed note bytes.
    /// - What: a changed or user-imported editorial head is a passive suggestion
    ///   only; no new text can inherit approval from an edition digest.
    /// - Dependencies: the exact approved editorial UUID, source, review time and note digest.
    package func matchesApprovedReferenceNote(_ note: VersionedSkillReferenceNoteRead) -> Bool {
        let expected: (String, String)
        switch self {
        case .renderedPWA:
            expected = ("F74FAAA2-730B-5B23-875C-F9FA3486B47F",
                        "971d042bf79256a19f52ec127d78837051e438f0d05b788f98193f982c75debb")
        case .localModelRoundTrip:
            expected = ("A1F8F7B5-F900-5401-8374-DD2CFF3088C3",
                        "3dbeea37574d171b7fccf0f0ce8b4f6f293b9a4bee277554c7c28c501266a1e9")
        case .animationTiming:
            expected = ("7C1C4BF3-75CA-5152-87AE-0C36DD5F65CA",
                        "161ce3a26bb65a1b9a0ccb729bf218788313c09e94f63fa70fbe716d70f7ba29")
        case .rustModules:
            expected = ("BB1D4EEF-B2A6-5B0C-825E-5860F064ABD8",
                        "be9ddd0582aabe930fdd823a6b88a77f64b45f0cdfa24c7e54295c66a222aa1c")
        case .reactComponents:
            expected = ("D79390B6-0EE5-544F-8D98-40720BF99796",
                        "5e9ce944181d21f92ac2c2ec981954afc3cf692c9c2156298e8859e9dac06c61")
        case .localStaticHTML:
            expected = ("B992BCAD-4625-5CFC-8A37-7BA4D5D76961",
                        "cba1c59c7701d36ecfa0d4e800f8029b506382161a0b0fcb3f9df6d4fff81f68")
        case .swiftModules:
            expected = ("018DEDCE-6CD3-5A6C-8B08-7757EC007C2F",
                        "0e1d1f5105f876e326432756b383f82f451dda197093c04891344521313e3376")
        case .syntheticLabelWrapping:
            expected = ("C1119FF6-A3AA-5D62-8B76-0C725DB48791",
                        "5d5567d9edb1386f367269c759227bafd93566eb22124b8f5db9afd26710bae0")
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

    package struct Prepared: Sendable {
        package let result: PointSkillRecommendationProjection.Result
        fileprivate let page: VersionedSkillSearchPage
        fileprivate let topic: ReviewedLocalReferenceTopic

        /// - Input: original explicitly prepared local database.
        /// - Output: false after a changed shelf, edition or current editorial note.
        /// - What: recheck only exact approved note text and unchanged visible metadata.
        /// - Dependencies: visible search page, pinned topic and bounded note read.
        package func isCurrent(database: DatabaseManager) throws -> Bool {
            guard try database.isVersionedSkillVisibleSearchPageCurrent(page) else { return false }
            for item in result.recommendations {
                guard let note = item.referenceNote else { continue }
                guard topic.matchesEdition(item.edition), topic.matchesApprovedReferenceNote(note),
                      let latest = try database.readCurrentReviewedSkillReferenceNote(target: note.target,
                        expectedGeneration: page.generation, expectedCatalogRevision: page.catalogRevision),
                      latest.noteID == note.noteID, latest.target == note.target,
                      latest.generation == note.generation, latest.catalogRevision == note.catalogRevision,
                      topic.matchesApprovedReferenceNote(latest),
                      latest.text.utf8.elementsEqual(note.text.utf8) else { return false }
            }
            return try database.isVersionedSkillVisibleSearchPageCurrent(page)
        }
    }

    /// - Input: a captured exact request owner, literal current human prompt,
    ///   storage generation/revision, and a live owner validator.
    /// - Output: passive recommendation facts for only this still-current request.
    /// - What: local indexed metadata read, then at most three exact editor-note reads;
    ///   exclusions and stale checks occur before note reads. Never reads imported body.
    /// - Dependencies: local SQLite search, editorial reference heads and current owner.
    package static func lookup(prompt: String, captured: PointSkillRecommendationProjection.Owner,
        database: DatabaseManager, current: () -> PointSkillRecommendationProjection.Owner?,
        exclusions: PointSkillRecommendationProjection.Exclusions? = nil,
        readNote: Bool = true)
        throws -> PointSkillRecommendationProjection.Result? {
        try prepare(prompt: prompt, captured: captured, database: database, current: current,
                    exclusions: exclusions, readNote: readNote)?.result
    }

    /// - Input: exact authored request, current owner and optional note/exclusion selection.
    /// - Output: bounded passive recommendations with their original visible-page witness.
    /// - What: retain exact shelf/catalog identity through final request composition.
    /// - Dependencies: current owner callback and reviewed first-party note lookup.
    package static func prepare(prompt: String, captured: PointSkillRecommendationProjection.Owner,
        database: DatabaseManager, current: () -> PointSkillRecommendationProjection.Owner?,
        exclusions: PointSkillRecommendationProjection.Exclusions? = nil, readNote: Bool = true)
        throws -> Prepared? {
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
        guard try database.isVersionedSkillVisibleSearchPageCurrent(page) else { return nil }
        guard readNote else { return .init(result: shortlist, page: page, topic: topic) }
        var notes: [VersionedSkillReferenceNoteRead] = []
        for item in shortlist.recommendations {
            guard notes.count < Projection.maximumReferenceNotes else { break }
            guard item.disposition == .metadataOnly, topic.matchesEdition(item.edition) else { continue }
            guard captured == current(), database.startupReadReceipt == captured.generation,
                  try database.readCurrentVersionedSkillCatalogRevision(expectedGeneration: captured.generation)
                    == captured.catalogRevision, try database.isVersionedSkillVisibleSearchPageCurrent(page)
            else { return nil }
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
        guard let result = Projection.project(captured: captured, current: current(), scored: scored,
                                               reviewedNotes: notes, exclusions: exclusions),
              try database.isVersionedSkillVisibleSearchPageCurrent(page) else { return nil }
        return .init(result: result, page: page, topic: topic)
    }
}
