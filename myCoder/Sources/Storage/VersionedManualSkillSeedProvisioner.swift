import Foundation

package struct VersionedManualSkillProvisioningReport: Equatable, Sendable {
    package enum Failure: Equatable, Sendable { case conflict, invalidPack, storage }
    /// Counts of successfully compared/committed editions in completed atomic batches.
    package let editionCount: Int
    package let guideCount: Int
    /// Exact unique reviewed inventory from preflight, not the sum of per-pack guide counts.
    package let expectedEditionCount: Int
    package let expectedGuideCount: Int
    package let completedBatchCount: Int
    package let expectedBatchCount: Int
    package let insertedCount: Int
    package let alreadyPresentCount: Int
    package let headChangedCount: Int
    package let failedBatchID: String?
    package let failure: Failure?
    package let reusedOperation: Bool

    package var isComplete: Bool {
        failedBatchID == nil && failure == nil && editionCount == expectedEditionCount
            && guideCount == expectedGuideCount && completedBatchCount == expectedBatchCount
    }

    fileprivate var reused: Self {
        .init(editionCount: editionCount, guideCount: guideCount,
              expectedEditionCount: expectedEditionCount, expectedGuideCount: expectedGuideCount,
              completedBatchCount: completedBatchCount, expectedBatchCount: expectedBatchCount,
              insertedCount: 0, alreadyPresentCount: editionCount, headChangedCount: 0,
              failedBatchID: failedBatchID, failure: failure, reusedOperation: true)
    }
}

/// One explicitly approved local library initialization. No active skill
/// registry, request-time selection, installation, tool or network dependency.
package actor VersionedManualSkillSeedProvisioner {
    // Constructed by the app's WorkspaceSharedServices, not a process singleton.

    private struct Work {
        let generation: DatabaseStartupReadReceipt
        let id: UUID
        let task: Task<VersionedManualSkillProvisioningReport, Error>
    }

    private struct Completed {
        let databaseID: ObjectIdentifier
        let generation: DatabaseStartupReadReceipt
        let report: VersionedManualSkillProvisioningReport
    }

    private var running: [ObjectIdentifier: Work] = [:]
    private var completed: Completed?

    package init() {}

    /// - Input: the explicitly initialized library's actual prepared manager and current generation.
    /// - Output: complete or honest partial reviewed-library receipt, or preflight/stale error.
    /// - What: coalesces simultaneous authorized openings; utility task does all disk/SQLite work.
    ///   A partial result is never cached as complete. No call from startup or ordinary sends.
    /// - Dependencies: pinned local approved packs and generation-bound atomic import.
    package func initializeReviewedLibrary(database: DatabaseManager, expectedGeneration: DatabaseStartupReadReceipt)
        async throws -> VersionedManualSkillProvisioningReport {
        guard database.startupReadReceipt == expectedGeneration else { throw VersionedSkillImportError.staleGeneration }
        let databaseID = ObjectIdentifier(database)
        if let completed, completed.databaseID == databaseID, completed.generation == expectedGeneration {
            return completed.report.reused
        }
        if let existing = running[databaseID], existing.generation == expectedGeneration {
            let report = try await existing.task.value
            guard database.startupReadReceipt == expectedGeneration else { throw VersionedSkillImportError.staleGeneration }
            return report.reused
        }
        let workID = UUID()
        let task = Task.detached(priority: .utility) {
            try Self.provision(database: database, generation: expectedGeneration)
        }
        running[databaseID] = .init(generation: expectedGeneration, id: workID, task: task)
        defer {
            if running[databaseID]?.id == workID { running.removeValue(forKey: databaseID) }
        }
        let report = try await task.value
        guard database.startupReadReceipt == expectedGeneration else { throw VersionedSkillImportError.staleGeneration }
        if report.isComplete, running[databaseID]?.id == workID {
            completed = .init(databaseID: databaseID, generation: expectedGeneration, report: report)
        }
        return report
    }

    /// - Input: prepared database identity and the approved bundled inventory.
    /// - Output: factual counters from successfully committed atomic batches.
    /// - What: preflights *all* approved local resources before any writes, then
    ///   loads one bounded pack per batch. A failing batch rolls back; previous
    ///   batches survive, and a later explicit retry reuses unchanged identities.
    /// - Dependencies: pinned seed/pack loaders, exact generation and immutable import.
    private static func provision(database: DatabaseManager, generation: DatabaseStartupReadReceipt)
        throws -> VersionedManualSkillProvisioningReport {
        guard database.startupReadReceipt == generation else { throw VersionedSkillImportError.staleGeneration }
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        guard database.startupReadReceipt == generation else { throw VersionedSkillImportError.staleGeneration }
        var progress = ProvisioningProgress(expectedEditions: inventory.editionCount,
            expectedGuides: inventory.logicalGuideCount, expectedBatches: inventory.descriptors.count + 1)
        let batches = [ReviewedBatch.manualSeed] + inventory.descriptors.map(ReviewedBatch.pack)
        for batch in batches {
            guard database.startupReadReceipt == generation else { throw VersionedSkillImportError.staleGeneration }
            do {
                let editions = try batch.editions()
                let receipts = try database.importReviewedSkillEditions(editions, expectedGeneration: generation)
                progress.record(editions: editions, receipts: receipts)
            } catch {
                // Never report previous-generation progress as a result in a
                // replaced database. No following batch can use an old receipt.
                guard database.startupReadReceipt == generation else { throw VersionedSkillImportError.staleGeneration }
                if (error as? VersionedSkillImportError) == .staleGeneration { throw error }
                return progress.report(failedBatchID: batch.id, failure: classification(error))
            }
        }
        return progress.report(failedBatchID: nil, failure: nil)
    }

    private enum ReviewedBatch {
        case manualSeed
        case pack(VersionedReviewedReferencePack.Descriptor)

        var id: String {
            switch self {
            case .manualSeed: return "manual-seed"
            case .pack(let descriptor): return descriptor.id
            }
        }

        /// - Input: this fixed approved batch descriptor.
        /// - Output: exact locally decoded editions.
        /// - What: revalidate the pinned snapshot before import, no external source discovery.
        /// - Dependencies: fixed approved resource loaders.
        func editions() throws -> [VersionedSkillImportEdition] {
            switch self {
            case .manualSeed:
                return try VersionedManualSkillSeed.bundledEditions()
            case .pack(let descriptor):
                return try VersionedReviewedReferencePack.bundledEditions(packID: descriptor.id)
            }
        }
    }

    /// - Input: underlying provisioning failure.
    /// - Output: bounded factual category for status display.
    /// - What: never expose imported data or raw SQLite error strings to a status view.
    /// - Dependencies: known typed validation and import errors.
    private static func classification(_ error: Error) -> VersionedManualSkillProvisioningReport.Failure {
        if let failure = error as? VersionedSkillImportError {
            switch failure {
            case .identityConflict, .bodyConflict, .headConflict: return .conflict
            case .invalidBatch, .invalidEdition: return .invalidPack
            default: return .storage
            }
        }
        if error is VersionedManualSkillSeed.SeedError || error is VersionedReviewedReferencePack.PackError {
            return .invalidPack
        }
        return .storage
    }
}

/// Keep only committed receipt counts and byte-exact logical IDs across
/// packs, never retain a growing collection of imported guide bodies.
private struct ProvisioningProgress {
    let expectedEditions: Int
    let expectedGuides: Int
    let expectedBatches: Int
    private var guides = Set<Data>()
    private var editionCount = 0
    private var insertedCount = 0
    private var headChangedCount = 0
    private var completedBatches = 0

    init(expectedEditions: Int, expectedGuides: Int, expectedBatches: Int) {
        self.expectedEditions = expectedEditions
        self.expectedGuides = expectedGuides
        self.expectedBatches = expectedBatches
    }

    /// - Input: one completed atomic batch and its committed import receipts.
    /// - Output: updated counts and exact set of processed guide IDs.
    /// - What: retain only metadata counts, not source bodies.
    /// - Dependencies: importer receipt contract.
    mutating func record(editions: [VersionedSkillImportEdition], receipts: [VersionedSkillImportReceipt]) {
        // The importer returns one receipt per edition, in input order, only after commit.
        editionCount += receipts.count
        insertedCount += receipts.filter { $0.disposition == .inserted }.count
        headChangedCount += receipts.filter(\.headChanged).count
        for edition in editions { guides.insert(Data(edition.guideID.utf8)) }
        completedBatches += 1
    }

    /// - Input: optional failed approved batch and sanitized category.
    /// - Output: exact processed versus expected inventory, never an inferred complete result.
    /// - What: records partial progress from earlier committed transactions.
    /// - Dependencies: retained counters and preflight counts.
    func report(failedBatchID: String?, failure: VersionedManualSkillProvisioningReport.Failure?)
        -> VersionedManualSkillProvisioningReport {
        .init(editionCount: editionCount, guideCount: guides.count,
              expectedEditionCount: expectedEditions, expectedGuideCount: expectedGuides,
              completedBatchCount: completedBatches, expectedBatchCount: expectedBatches,
              insertedCount: insertedCount, alreadyPresentCount: editionCount - insertedCount,
              headChangedCount: headChangedCount, failedBatchID: failedBatchID, failure: failure, reusedOperation: false)
    }
}
