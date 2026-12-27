import Foundation

package struct VersionedManualSkillProvisioningReport: Equatable, Sendable {
    package let editionCount: Int
    package let guideCount: Int
    package let insertedCount: Int
    package let alreadyPresentCount: Int
    package let headChangedCount: Int
    package let reusedOperation: Bool

    fileprivate var reused: Self {
        .init(editionCount: editionCount, guideCount: guideCount, insertedCount: 0,
              alreadyPresentCount: editionCount, headChangedCount: 0, reusedOperation: true)
    }
}

/// One explicitly approved local library initialization. No active skill
/// registry, request-time selection, installation, tool or network dependency.
package actor VersionedManualSkillSeedProvisioner {
    package static let shared = VersionedManualSkillSeedProvisioner()
    /// Counts of the exact reviewed, pinned bundled manifest; no body load to present approval.
    package static let reviewedEditionCount = 9
    package static let reviewedGuideCount = 8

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
    /// - Output: committed local seed receipt, or a stale/validation/write error.
    /// - What: coalesces simultaneous authorized openings for the same database/generation;
    ///   disk/decoding/SQLite work happens on a utility task, not the UI actor.
    ///   No call is made by startup or ordinary send paths. Closing a view does not
    ///   invalidate an already approved transaction; callers recheck presentation on delivery.
    /// - Dependencies: pinned local seed, exact prepared generation, immutable import.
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
        if running[databaseID]?.id == workID {
            completed = .init(databaseID: databaseID, generation: expectedGeneration, report: report)
        }
        return report
    }

    /// - Input: prepared database identity captured by the explicit initialization.
    /// - Output: factual counts from the committed nine-edition/eight-guide batch.
    /// - What: loads only the pinned bundled records and never claims a compatibility check.
    /// - Dependencies: VersionedManualSkillSeed and generation-bound import.
    private static func provision(database: DatabaseManager, generation: DatabaseStartupReadReceipt)
        throws -> VersionedManualSkillProvisioningReport {
        guard database.startupReadReceipt == generation else { throw VersionedSkillImportError.staleGeneration }
        let editions = try VersionedManualSkillSeed.bundledEditions()
        let guides = Set(editions.map { Data($0.guideID.utf8) }).count
        guard editions.count == reviewedEditionCount, guides == reviewedGuideCount else {
            throw VersionedManualSkillSeed.SeedError.invalidManifest
        }
        let result = try database.importReviewedSkillEditions(editions, expectedGeneration: generation)
        let inserted = result.filter { $0.disposition == .inserted }.count
        return .init(editionCount: result.count, guideCount: guides, insertedCount: inserted,
                     alreadyPresentCount: result.count - inserted, headChangedCount: result.filter(\.headChanged).count,
                     reusedOperation: false)
    }
}
