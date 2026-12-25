import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Exact metadata-only navigation of the real ordinary canonical local tail.
/// This stage never constructs a saved preview row or a parallel message store.
@MainActor
package enum PassiveOrdinaryLatestTenNavigation {
    /// Only an actually applied, exact ordinary page can supply this prior
    /// metadata witness. It is not authority to apply or scroll another page.
    package struct Witness: Sendable {
        package let opening: PassiveVisualHistorySource.Opening
        package let receipt: PassiveVisualHistoryOrdinaryNavigationReceipt

        fileprivate init(opening: PassiveVisualHistorySource.Opening, receipt: PassiveVisualHistoryOrdinaryNavigationReceipt) {
            self.opening = opening
            self.receipt = receipt
        }

        /// - Input: exact current scene, route and hydration visit.
        /// - Output: whether this source witness can be considered for a new page.
        /// - What: a new native revision never reuses old scroll authority; an
        ///   unchanged owner may ask storage to reprove the exact continued frontier.
        /// - Dependencies: byte-exact PassiveVisualHistoryScope equality.
        package nonisolated func belongs(to scope: PassiveVisualHistoryScope) -> Bool {
            PassiveVisualHistoryScope(owner: scope.owner, projectRoot: scope.projectRoot,
                sessionDirectory: scope.sessionDirectory, hydrationVisitID: scope.hydrationVisitID,
                sourceRevision: opening.scope.sourceRevision) == opening.scope
        }
    }

    package struct Capture {
        package let source: PassiveVisualHistorySource
        package let scope: PassiveVisualHistoryScope
        package let bridge: DatabaseBridge
        package let rawKeys: [PassiveVisualHistoryResidentKey]
        package let windowStart: Int
        package let nativeStamp: PassiveLazyPrependStamp
        package let witness: Witness?

        package init(source: PassiveVisualHistorySource, scope: PassiveVisualHistoryScope, bridge: DatabaseBridge,
                     rawKeys: [PassiveVisualHistoryResidentKey], windowStart: Int, nativeStamp: PassiveLazyPrependStamp,
                     witness: Witness? = nil) {
            self.source = source
            self.scope = scope
            self.bridge = bridge
            self.rawKeys = rawKeys
            self.windowStart = windowStart
            self.nativeStamp = nativeStamp
            self.witness = witness
        }
    }

    /// - Input: current resident canonical tail and the existing older-row flag.
    /// - Output: whether this explicit local navigation may need exact boundary proof.
    /// - What: ten resident user anchors alone do not exclude older unanchored
    ///   rows when the saved chat has no eleventh user. Eleven anchors prove
    ///   the latest ten begin inside this tail; an exhausted tail needs no read.
    /// - Dependencies: actual resident Message roles and existing page boundary.
    package static func mayNeedBoundaryProof(resident: [Message], hasOlderRows: Bool) -> Bool {
        hasOlderRows && !resident.isEmpty
            && resident.lazy.filter({ $0.role == .user }).prefix(11).count < 11
    }

    package struct Plan: Sendable {
        package let opening: PassiveVisualHistorySource.Opening
        package let navigation: PassiveVisualHistoryOrdinaryNavigationPlan
    }

    /// - Input: one exact scene-owned resident tail.
    /// - Output: metadata-only latest-ten resident boundary or preceding page receipt.
    /// - What: no visual payload, no speculative canonical loading or provider.
    /// - Dependencies: exact persisted source/epoch and bounded ordered resident keys.
    package nonisolated static func prepare(source: PassiveVisualHistorySource, scope: PassiveVisualHistoryScope,
                                           rawKeys: [PassiveVisualHistoryResidentKey], start: Int,
                                           witness: Witness? = nil, recover: Bool = false) -> Plan? {
        do {
            if recover {
                // Only a later independently admitted user input may request
                // a fresh long-tail proof after the previous epoch failed.
                guard let witness, witness.belongs(to: scope),
                      let opening = try source.open(scope: scope),
                      let navigation = try source.recoverOrdinaryNavigation(opening: opening, currentScope: scope,
                        residentSuffix: rawKeys, residentWindowStart: start, rowLimit: ChatWindowLogic.pageSize) else { return nil }
                return .init(opening: opening, navigation: navigation)
            }
            if let witness {
                guard witness.belongs(to: scope),
                      let resumed = try source.resumeOrdinaryNavigation(opening: witness.opening, currentScope: scope,
                        previousReceipt: witness.receipt, residentSuffix: rawKeys,
                        residentWindowStart: start, rowLimit: ChatWindowLogic.pageSize) else { return nil }
                return .init(opening: resumed.opening, navigation: resumed.plan)
            }
            guard let opening = try source.open(scope: scope),
                  let navigation = try source.prepareOrdinaryNavigation(opening: opening, currentScope: scope,
                      residentSuffix: rawKeys, residentWindowStart: start, rowLimit: ChatWindowLogic.pageSize)
            else { return nil }
            return .init(opening: opening, navigation: navigation)
        } catch {
            return nil
        }
    }

    package struct ApplyResult {
        package let applied: Bool
        package let witness: Witness?
    }

    /// - Input: exact metadata receipt, actual visible page reservation and current-owner guard.
    /// - Output: the existing ordinary local page applies only after verified returned IDs and native ownership.
    /// - What: all newly resident rows use the original MessageRow actions;
    ///   neither a read-only substitute nor remote seek is introduced.
    /// - Dependencies: strict source authorizer and actual native pre-apply hook.
    @discardableResult
    package static func apply(_ plan: Plan, receipt: PassiveVisualHistoryOrdinaryNavigationReceipt,
                              capture: Capture, store: MessageStore, native: PassiveLazyPrependRuntime,
                              requestID: UUID, isCurrent: @escaping @MainActor (Bool) -> Bool) async -> ApplyResult {
        guard isCurrent(false), native.hasExactDirectPage(requestID, armed: false),
              (try? capture.source.isCurrent(opening: plan.opening, currentScope: capture.scope)) == true // best-effort: unreadable or stale local epoch denies this page
        else {
            native.finishPage(requestID: requestID, applied: false)
            return .init(applied: false, witness: nil)
        }
        let applied = await store.loadOlderFromDatabaseInBackground(
            sessionId: capture.scope.owner.chatID, pageSize: receipt.rowCount, ordinaryNavigationReceipt: receipt,
            ordinaryNavigationInterval: plan.opening.interval,
            authorizesPreparedPage: { prepared, resident, start in
                guard isCurrent(true), native.hasExactDirectPage(requestID, armed: false),
                      (try? capture.source.authorizesOrdinaryPreparedPage(opening: plan.opening, // best-effort: exact actual prepared read/epoch failure denies mutation
                          currentScope: capture.scope, receipt: receipt, currentResident: resident,
                          prepared: prepared, currentWindowStart: start)) == true else { return false }
                return native.armWillPrepend(requestID: requestID)
                    && native.hasExactDirectPage(requestID, armed: true)
            }, beforeVisiblePrepend: {
                isCurrent(true) && native.hasExactDirectPage(requestID, armed: true)
            })
        native.finishPage(requestID: requestID, applied: applied)
        // A successful exact canonical apply alone can issue this witness.
        // The next actual native page still needs its own fresh reservation.
        return .init(applied: applied, witness: applied ? .init(opening: plan.opening, receipt: receipt) : nil)
    }
}
