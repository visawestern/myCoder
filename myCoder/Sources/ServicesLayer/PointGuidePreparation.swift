import Foundation
import MyCoderCore
import MyCoderStorage

/// Purely local additions to an existing user request. Indexed guide bodies
/// and imported instructions are deliberately outside this interface.
@MainActor
package enum PointGuidePreparation {
    package typealias Projection = PointSkillRecommendationProjection
    package struct Result: Sendable {
        package let text: String
        package let guides: [PointRequestSnapshot.Guide]

        package init(text: String, guides: [PointRequestSnapshot.Guide] = []) {
            self.text = text
            self.guides = guides
        }
    }

    /// - Input: actual prepared user element, exact current owner, exclusion and window.
    /// - Output: unchanged element or one approved bounded note with a saved receipt.
    /// - What: fail closed on changed visits, versions, attachments and missing evidence.
    /// - Dependencies: existing SQLite lookup, allowance and encoder budget.
    package static func prepare(prompt: String, base: SendContextPreparation, system: String,
        limit: Int, database: DatabaseManager, owner: Projection.Owner, includeNote: Bool,
        current: () -> Projection.Owner?) throws -> Result {
        let unmodified = Result(text: base.modelText)
        guard base.onlyCurrentRequest, owner == current(), owner.matchesPrompt(prompt),
              database.startupReadReceipt == owner.generation,
              try database.readCurrentVersionedSkillCatalogRevision(expectedGeneration: owner.generation)
                == owner.catalogRevision else { return unmodified }
        var guides: [PointRequestSnapshot.Guide] = []
        var text = base.modelText
        if let topic = ReviewedLocalReferenceTopic.match(prompt, mode: owner.mode),
           let batch = try ReviewedLocalReferenceLookup.lookup(prompt: prompt, captured: owner,
                database: database, current: current, readNote: includeNote),
           let result = batch.recommendations.first(where: { topic.matchesEdition($0.edition) }) {
            let supplement = includeNote ? ReviewedLocalReferenceSupplement.propose(
                prompt: prompt, base: base, system: system, prior: [], fullWindowTokens: limit,
                attachmentCount: 0, result: batch, current: current()) : nil
            let edition = result.edition
            let status: PointRequestSnapshot.Guide.Status = includeNote
                ? (supplement == nil ? .metadata : .included) : .excluded
            guides.append(.init(id: edition.guideID, version: edition.versionLabel,
                title: result.name ?? edition.guideID, source: edition.sourceOrigin + "/" + edition.sourceLocator,
                revision: edition.sourceRevision, status: status, note: supplement?.renderedNote ?? result.referenceNote?.text,
                noteSHA256: supplement.map { Projection.digest($0.renderedNote) }, preparedTextSHA256: supplement?.preparedUserTextSHA256))
            text = supplement?.userText ?? text
        }
        guard owner == current() else { return unmodified }
        if includeNote, let query = ReviewedLocalReferenceTopic.metadataQuery(prompt, mode: owner.mode),
           let page = try database.searchVersionedSkillsForTask(query, expectedGeneration: owner.generation),
           page.generation == owner.generation, page.catalogRevision == owner.catalogRevision,
           page.query == query, current() == owner {
            appendMatches(page, to: &guides)
        }
        guard current() == owner, try database.readCurrentVersionedSkillCatalogRevision(
            expectedGeneration: owner.generation) == owner.catalogRevision else { return unmodified }
        return Result(text: text, guides: guides)
    }

    /// - Input: current indexed metadata observations, never imported bodies.
    /// - Output: at most five distinct guide identities in stable search order.
    /// - What: show additional lexical matches only as suggestions for reading.
    /// - Dependencies: current-edition filter, literal term matches and scoped search.
    private static func appendMatches(_ page: VersionedSkillTaskRelevancePage,
                                      to guides: inout [PointRequestSnapshot.Guide]) {
        for match in page.matches {
            guard guides.count < Projection.maximumRecommendations else { break }
            let hit = match.edition
            guard hit.isCurrent, match.hasMultipleTopics, let edition = Projection.Edition(hit: hit),
                  !guides.contains(where: { $0.id == edition.guideID }),
                  hit.licenseID?.isEmpty == false, edition.sourceOrigin.hasPrefix("github:"),
                  !hit.name.isEmpty, PointTaskEvent.excerpt(hit.name) == hit.name else { continue }
            let source = edition.sourceOrigin + "/" + edition.sourceLocator
            guard PointTaskEvent.excerpt(source) == source, PointTaskEvent.excerpt(edition.sourceRevision) == edition.sourceRevision
            else { continue }
            guides.append(.init(id: edition.guideID, version: edition.versionLabel, title: hit.name, source: source,
                                revision: edition.sourceRevision, status: .metadata))
        }
    }
}
