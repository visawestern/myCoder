import Foundation
import MyCoderCore
import MyCoderStorage

/// Explicit journal owner for one prepared ordinary H05 turn.
/// No work, authority, raw-history change or dispatch at construction.
@MainActor package final class OrdinaryCompactionArchiveSessionBinding {
    private let owner: OrdinaryStoredHistoryOwner
    private let storage: LocalCommandStorageStamp
    private let proof: OrdinaryWireAuthoredProof
    private let systemPrompt: String
    private let dialect: OrdinaryWireHistory.Dialect
    private let bridge: DatabaseBridge

    package init(prepared: PreparedOrdinaryDirectHistory) {
        owner = prepared.binding.owner
        storage = prepared.binding.storage
        bridge = prepared.binding.bridge
        proof = prepared.authoredProof
        systemPrompt = prepared.systemPrompt
        dialect = prepared.dialect
    }

    package var wireDialect: OrdinaryWireHistory.Dialect { dialect }

    /// - Input: Current exact physical owner, normalized URL, raw canonical body and layout.
    /// - Output: Independently storage-verified archive, nil or refusal.
    /// - What: Reapply only after current H05 claim; never grant dispatch authority.
    /// - Dependencies: DatabaseBridge, H05 authored proof.
    func reapply(physicalOwner: OrdinaryContextOverflowClassifier.Owner, endpoint: Data,
                 body: Data, layout: OrdinaryEstimatedCompactionFallback.Layout) async throws -> OrdinaryCompactionReappliedArchive? {
        try await bridge.reapplyOrdinaryCompactionArchive(owner: owner, storage: storage, authoredProof: proof,
            physicalOwner: physicalOwner, endpoint: endpoint, dialect: dialect, systemPrompt: systemPrompt,
            body: body, layout: layout)
    }

    /// - Input: Normalized actual completion URL.
    /// - Output: Per-logical-round journal owner; no reservation yet.
    /// - What: Bind exact reservation and policy source through summary/successor.
    /// - Dependencies: Recovery JournalHooks.
    func journal(endpoint: Data) -> Round { Round(binding: self, endpoint: endpoint) }

    @MainActor final class Round {
        private let binding: OrdinaryCompactionArchiveSessionBinding
        private let endpoint: Data
        private var reservation: OrdinaryCompactionReservation?
        private var reservedRequest: OrdinaryEstimatedCompactionFallback.Request?
        private var reservedScope: OrdinaryCompactionRecovery.Scope?

        init(binding: OrdinaryCompactionArchiveSessionBinding, endpoint: Data) {
            self.binding = binding
            self.endpoint = endpoint
        }

        var hooks: OrdinaryCompactionRecovery.JournalHooks {
            .init(reserve: { request, scope, summary in try await self.reserve(request, scope: scope, summary: summary) },
                  accept: { receipt, prepared in try await self.accept(receipt, prepared: prepared) })
        }

        /// - Input: Exact policy request, scope and tool-free synthetic summary command.
        /// - Output: Durable one-use reservation or failure before POST.
        /// - What: Guard the complete prefix and consume summary budget in SQLite.
        /// - Dependencies: DatabaseBridge.reserveOrdinaryCompaction.
        private func reserve(_ request: OrdinaryEstimatedCompactionFallback.Request,
                             scope: OrdinaryCompactionRecovery.Scope, summary: OrdinaryCompactionSummary.Command) async throws {
            guard reservation == nil, request.owner == scope.owner, request.encodedBody == scope.historyRevision,
                  summary.source == scope else { throw OrdinaryCompactionInterrupted() }
            let b = binding
            let claimed = try await b.bridge.reserveOrdinaryCompaction(owner: b.owner, expectedStorage: b.storage,
                authoredProof: b.proof, request: request, logicalRequest: scope.logicalRequestID, endpoint: endpoint,
                dialect: b.dialect, systemPrompt: b.systemPrompt, summaryCommand: summary.commandID, summaryBody: summary.expectedBody)
            reservation = claimed
            reservedRequest = request
            reservedScope = scope
        }

        /// - Input: Actual paired accepted responses and exact validated successor.
        /// - Output: Durable acceptance or unconfirmed physical success.
        /// - What: Never change raw history or redispatch on journal failure.
        /// - Dependencies: DatabaseBridge.acceptOrdinaryCompaction.
        private func accept(_ receipt: OrdinaryCompactionRecovery.Receipt,
                            prepared: OrdinaryEstimatedCompactionFallback.Prepared) async throws {
            guard let reservation, let request = reservedRequest, let scope = reservedScope,
                  receipt.source == scope, receipt.successor.owner == prepared.newOwner else {
                throw OrdinaryCompactionInterrupted()
            }
            let b = binding
            _ = try await b.bridge.acceptOrdinaryCompaction(reservation, authoredProof: b.proof, request: request,
                prepared: prepared, endpoint: endpoint, systemPrompt: b.systemPrompt, physical: receipt.physicalAcceptance)
            self.reservation = nil
            reservedRequest = nil
            reservedScope = nil
        }

        /// - Input: A failed/held/stopped recovery, never an accepted unconfirmed successor.
        /// - Output: Consumed abandonment or reserved state on storage failure.
        /// - What: Do not refund summary budget or launch retry.
        /// - Dependencies: DatabaseBridge.abandonOrdinaryCompaction.
        func abandonIfReserved() async {
            guard let reservation else { return }
            do {
                try await binding.bridge.abandonOrdinaryCompaction(reservation)
                self.reservation = nil
            } catch {
                // Still reserved and consumed. Never reclassify or retry.
            }
        }
    }
}
