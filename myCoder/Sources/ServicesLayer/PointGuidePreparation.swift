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
        actualMetadataScope: OrdinaryStoredHistoryScope? = nil, actualRecords: [FileIndexRecord] = [],
        agentMode: AgentMode? = nil, current: () -> Projection.Owner?) throws -> Result {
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
                noteSHA256: supplement.map { Projection.digest($0.renderedNote) }, preparedTextSHA256: supplement?.preparedUserTextSHA256,
                editionSHA256: edition.bodySHA256))
            text = supplement?.userText ?? text
        }
        guard owner == current() else { return unmodified }
        let stagedMetadata: PointActualTaskMetadata.Prepared?
        if includeNote, let actualMetadataScope, let agentMode {
            // Metadata is advisory. A failed owner/manifest/read must not block the reviewed note.
            stagedMetadata = try? PointActualTaskMetadata.prepareRecommendations(prompt: prompt, agentMode: agentMode, // best-effort: optional metadata; keep the original request on read failure
                storedScope: actualMetadataScope, records: actualRecords, owner: owner,
                database: database, current: current)
        } else { stagedMetadata = nil }
        let finalOwner = current()
        guard finalOwner == owner, try database.readCurrentVersionedSkillCatalogRevision(
            expectedGeneration: owner.generation) == owner.catalogRevision else { return unmodified }
        if let stagedMetadata,
           let matches = try? PointActualTaskMetadata.metadataForPublication(stagedMetadata, prompt: prompt, // best-effort: stale or unavailable metadata must never be published
                records: actualRecords, database: database, currentOwner: finalOwner) {
            for suggestion in matches where !guides.contains(where: { $0.id.utf8.elementsEqual(suggestion.id.utf8) }) {
                guard guides.count < Projection.maximumRecommendations else { break }
                guides.append(suggestion)
            }
        }
        return Result(text: text, guides: guides)
    }

}
