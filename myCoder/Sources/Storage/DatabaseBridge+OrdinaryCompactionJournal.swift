import Foundation
import MyCoderCore

extension DatabaseBridge {
    /// - Input: exact live ordinary owner, rendered-independent authored proof and actual request/summary bytes.
    /// - Output: durable one-attempt reservation or explicit failed admission.
    /// - What: run SQL source validation off MainActor before any summary dispatch.
    /// - Dependencies: DatabaseManager.reserveOrdinaryCompaction, storage queue.
    package func reserveOrdinaryCompaction(
        owner: OrdinaryStoredHistoryOwner, expectedStorage: LocalCommandStorageStamp,
        authoredProof: OrdinaryWireAuthoredProof, request: OrdinaryEstimatedCompactionFallback.Request,
        logicalRequest: UUID, endpoint: Data, dialect: OrdinaryWireHistory.Dialect, systemPrompt: String?,
        summaryCommand: UUID, summaryBody: Data
    ) async throws -> OrdinaryCompactionReservation {
        try Task.checkCancellation()
        return try await ordinaryCompactionOnQueue { manager in
            try manager.reserveOrdinaryCompaction(owner: owner, expectedStorage: expectedStorage, authoredProof: authoredProof,
                request: request, logicalRequest: logicalRequest, endpoint: endpoint, dialect: dialect,
                systemPrompt: systemPrompt, summaryCommand: summaryCommand, summaryBody: summaryBody)
        }
    }

    /// - Input: reserved exact source plus actual physically accepted summary/successor witness.
    /// - Output: durable accepted replacement or explicit failure.
    /// - What: preserve observed physical acceptance even if the caller is subsequently cancelled; SQL CAS still gates it.
    /// - Dependencies: DatabaseManager.acceptOrdinaryCompaction, storage queue.
    package func acceptOrdinaryCompaction(
        _ reservation: OrdinaryCompactionReservation, authoredProof: OrdinaryWireAuthoredProof,
        request: OrdinaryEstimatedCompactionFallback.Request, prepared: OrdinaryEstimatedCompactionFallback.Prepared,
        endpoint: Data, systemPrompt: String?, physical: OrdinaryCompactionPhysicalEvidence.Accepted
    ) async throws -> OrdinaryCompactionArchiveEvidence.Replacement {
        try await ordinaryCompactionOnQueue { manager in
            try manager.acceptOrdinaryCompaction(reservation, authoredProof: authoredProof, request: request,
                prepared: prepared, endpoint: endpoint, systemPrompt: systemPrompt, physical: physical)
        }
    }

    /// - Input: exact consumed reservation.
    /// - Output: abandoned journal checkpoint, or explicit stale failure.
    /// - What: record no success and never release already consumed budget.
    /// - Dependencies: DatabaseManager.abandonOrdinaryCompaction, storage queue.
    package func abandonOrdinaryCompaction(_ reservation: OrdinaryCompactionReservation) async throws {
        try await ordinaryCompactionOnQueue { manager in try manager.abandonOrdinaryCompaction(reservation) }
    }

    /// - Input: already authorized fresh turn and exact raw canonical body/layout.
    /// - Output: same-owner valid historical summary substitution or nil.
    /// - What: perform bounded archive lookup and complete source revalidation, not dispatch.
    /// - Dependencies: DatabaseManager.reapplyOrdinaryCompactionArchive, storage queue.
    package func reapplyOrdinaryCompactionArchive(
        owner: OrdinaryStoredHistoryOwner, storage: LocalCommandStorageStamp, authoredProof: OrdinaryWireAuthoredProof,
        physicalOwner: OrdinaryContextOverflowClassifier.Owner, endpoint: Data, dialect: OrdinaryWireHistory.Dialect,
        systemPrompt: String?, body: Data, layout: OrdinaryEstimatedCompactionFallback.Layout
    ) async throws -> OrdinaryCompactionReappliedArchive? {
        try Task.checkCancellation()
        let result = try await ordinaryCompactionOnQueue { manager in
            try manager.reapplyOrdinaryCompactionArchive(owner: owner, storage: storage, authoredProof: authoredProof,
                physicalOwner: physicalOwner, endpoint: endpoint, dialect: dialect, systemPrompt: systemPrompt,
                body: body, layout: layout)
        }
        try Task.checkCancellation()
        return result
    }

    /// - Input: exact Sendable storage operation and retained owner manager.
    /// - Output: committed SQL result or thrown failure.
    /// - What: execute only on the existing storage queue.
    /// - Dependencies: DatabaseManager.queue, checked continuation.
    private func ordinaryCompactionOnQueue<T: Sendable>(
        _ operation: @escaping @Sendable (DatabaseManager) throws -> T
    ) async throws -> T {
        let manager = db
        return try await withCheckedThrowingContinuation { continuation in
            manager.queue.async {
                do { continuation.resume(returning: try operation(manager)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
}
