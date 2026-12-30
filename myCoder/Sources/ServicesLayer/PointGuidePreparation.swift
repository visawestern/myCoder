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
        package let editorial: Editorial?

        package init(text: String, guides: [PointRequestSnapshot.Guide] = []) {
            self.text = text
            self.guides = guides
            editorial = nil
        }

        fileprivate init(text: String, guides: [PointRequestSnapshot.Guide], editorial: Editorial?) {
            self.text = text
            self.guides = guides
            self.editorial = editorial
        }
    }

    /// Exact visible shelf/edition/note from the same approved composition.
    package struct Editorial: Sendable {
        let lookup: ReviewedLocalReferenceLookup.Prepared
        let human: TaskGuidanceStoredHumanObservation
        package let supplement: ReviewedLocalReferenceSupplement.Prepared
        package var owner: Projection.Owner { lookup.result.owner }

        /// - Input: the original bound catalog and physical database.
        /// - Output: true only while the approved shelf and note are unchanged.
        /// - What: revalidate before transmitting the composed user-data appendix.
        /// - Dependencies: original page witness and pinned editorial note.
        package func isCurrent(database: DatabaseManager) throws -> Bool {
            try lookup.isCurrent(database: database)
        }

        /// - Input: the physical compiled human/shell after the authorized metadata update.
        /// - Output: original authored row, owner and text-part identity only.
        /// - What: refuse rebinding the approved note to a replacement human with matching text.
        /// - Dependencies: original bounded saved-human observation.
        package func matchesOriginalHuman(_ stored: TaskGuidancePointStoredObservation) -> Bool {
            human.owner == stored.owner && human.storage == stored.storage
                && human.rowID == stored.humanRowID && human.createdAtSeconds == stored.humanCreated
                && human.parts.count == 1 && human.parts.first.map { Data($0.id.utf8) } == stored.humanTextPartID
        }
    }

    /// - Input: actual prepared user element, exact current owner, exclusion and window.
    /// - Output: unchanged element or one approved bounded note with a saved receipt.
    /// - What: fail closed on changed visits, versions, attachments and missing evidence.
    /// - Dependencies: existing SQLite lookup, allowance and encoder budget.
    package static func prepare(prompt: String, base: SendContextPreparation, system: String,
        limit: Int, database: DatabaseManager, owner: Projection.Owner, includeNote: Bool,
        actualMetadataScope: OrdinaryStoredHistoryScope? = nil, actualRecords: [FileIndexRecord] = [],
        agentMode: AgentMode? = nil, allowSupplement: Bool = true, current: () -> Projection.Owner?) throws -> Result {
        let unmodified = Result(text: base.modelText)
        guard base.onlyCurrentRequest, owner == current(), owner.matchesPrompt(prompt),
              database.startupReadReceipt == owner.generation,
              try database.readCurrentVersionedSkillCatalogRevision(expectedGeneration: owner.generation)
                == owner.catalogRevision else { return unmodified }
        var guides: [PointRequestSnapshot.Guide] = []
        var text = base.modelText
        var editorial: Editorial?
        var stagedEditorial: (lookup: ReviewedLocalReferenceLookup.Prepared,
                              human: TaskGuidanceStoredHumanObservation)?
        if let topic = ReviewedLocalReferenceTopic.match(prompt, mode: owner.mode),
           let human = savedEditorialHuman(prompt: prompt, owner: owner, database: database),
           let lookup = try ReviewedLocalReferenceLookup.prepare(prompt: prompt, captured: owner,
                database: database, current: current, readNote: includeNote && allowSupplement),
           let result = lookup.result.recommendations.first(where: { topic.matchesEdition($0.edition) }) {
            let batch = lookup.result
            stagedEditorial = (lookup, human)
            let supplement = includeNote && allowSupplement ? ReviewedLocalReferenceSupplement.propose(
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
            editorial = supplement.map { Editorial(lookup: lookup, human: human, supplement: $0) }
        }
        guard owner == current() else { return unmodified }
        let stagedMetadata = optionalMetadata(prompt: prompt, includeNote: includeNote, agentMode: agentMode,
            storedScope: actualMetadataScope, records: actualRecords, owner: owner, database: database, current: current)
        let finalOwner = current()
        guard finalOwner == owner, try database.readCurrentVersionedSkillCatalogRevision(
            expectedGeneration: owner.generation) == owner.catalogRevision else { return unmodified }
        if let stagedEditorial, !editorialStillCurrent(stagedEditorial, prompt: prompt, owner: owner, database: database) {
            guides = []
            text = base.modelText
            editorial = nil
        }
        if let stagedMetadata,
           let matches = try? PointActualTaskMetadata.metadataForPublication(stagedMetadata, prompt: prompt, // best-effort: stale or unavailable metadata must never be published
                records: actualRecords, database: database, currentOwner: finalOwner) {
            for suggestion in matches where !guides.contains(where: { $0.id.utf8.elementsEqual(suggestion.id.utf8) }) {
                guard guides.count < Projection.maximumRecommendations else { break }
                guides.append(suggestion)
            }
        }
        guard !Task.isCancelled else { return unmodified }
        return Result(text: text, guides: guides, editorial: editorial)
    }

    /// - Input: actual prepared owner and existing indexed records.
    /// - Output: optional inert staged metadata, never an authored note or permission.
    /// - What: optional metadata cannot block the independently reviewed note.
    /// - Dependencies: bounded manifest evidence and owned metadata query.
    private static func optionalMetadata(prompt: String, includeNote: Bool, agentMode: AgentMode?,
        storedScope: OrdinaryStoredHistoryScope?, records: [FileIndexRecord], owner: Projection.Owner,
        database: DatabaseManager, current: () -> Projection.Owner?) -> PointActualTaskMetadata.Prepared? {
        guard includeNote, let agentMode, !records.isEmpty else { return nil }
        do { return try PointActualTaskMetadata.prepareRecommendations(prompt: prompt, agentMode: agentMode,
            storedScope: storedScope, records: records, owner: owner, database: database, current: current) }
        catch { return nil } // Advisory metadata failure keeps the original request.
    }

    /// - Input: staged note/page and original exact authored owner.
    /// - Output: false after a superseding human or hidden/changed editorial edition.
    /// - What: after the final external callback recheck both physical evidence sources.
    /// - Dependencies: latest saved human and unchanged visible note/page.
    private static func editorialStillCurrent(_ staged: (lookup: ReviewedLocalReferenceLookup.Prepared,
        human: TaskGuidanceStoredHumanObservation), prompt: String, owner: Projection.Owner,
        database: DatabaseManager) -> Bool {
        guard sameEditorialHuman(savedEditorialHuman(prompt: prompt, owner: owner, database: database),
                                  staged.human) else { return false }
        do { return try staged.lookup.isCurrent(database: database) }
        catch { return false } // An unavailable optional reference never reaches the request.
    }

    /// - Input: original authored literal and current saved-project owner.
    /// - Output: latest exact human or nil after stale/unavailable storage.
    /// - What: never read a different chat or draft to derive an editorial reference.
    /// - Dependencies: owner-bound read-only newest-human storage.
    private static func savedEditorialHuman(prompt: String, owner: Projection.Owner,
                                            database: DatabaseManager) -> TaskGuidanceStoredHumanObservation? {
        guard !Task.isCancelled else { return nil }
        do {
            return try database.readPointEditorialLatestHuman(scope: owner.scope,
                expectedGeneration: owner.generation, userID: owner.userID, rawAuthoredText: prompt)
        } catch { return nil } // Optional editorial text requires exact current stored ownership.
    }

    /// - Input: newly read and original bounded newest-human observations.
    /// - Output: true only for the same physical records and authored bytes.
    /// - What: compare the initial text part identity, raw metadata and completion.
    /// - Dependencies: exact owner/storage and ordered validated text parts.
    private static func sameEditorialHuman(_ lhs: TaskGuidanceStoredHumanObservation?,
                                           _ rhs: TaskGuidanceStoredHumanObservation) -> Bool {
        guard let lhs, lhs.owner == rhs.owner, lhs.storage == rhs.storage,
              lhs.rowID == rhs.rowID, lhs.createdAtSeconds == rhs.createdAtSeconds,
              lhs.record.isFinished == rhs.record.isFinished,
              lhs.record.content.utf8.elementsEqual(rhs.record.content.utf8),
              lhs.record.metadata.map({ Data($0.utf8) }) == rhs.record.metadata.map({ Data($0.utf8) }),
              lhs.parts.count == 1, rhs.parts.count == 1,
              let left = lhs.parts.first, let right = rhs.parts.first else { return false }
        return left.id.utf8.elementsEqual(right.id.utf8)
            && left.messageId.utf8.elementsEqual(right.messageId.utf8)
            && left.type.utf8.elementsEqual(right.type.utf8)
            && left.content.map({ Data($0.utf8) }) == right.content.map({ Data($0.utf8) })
            && left.sequenceOrder == right.sequenceOrder
    }
}
