import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Exact metadata-only navigation of the real ordinary canonical local tail.
/// This stage never constructs a saved preview row or a parallel message store.
@MainActor
package enum PassiveOrdinaryLatestTenNavigation {
    package struct Capture {
        package let source: PassiveVisualHistorySource
        package let scope: PassiveVisualHistoryScope
        package let bridge: DatabaseBridge
        package let rawKeys: [PassiveVisualHistoryResidentKey]
        package let windowStart: Int
        package let nativeStamp: PassiveLazyPrependStamp

        package init(source: PassiveVisualHistorySource, scope: PassiveVisualHistoryScope, bridge: DatabaseBridge,
                     rawKeys: [PassiveVisualHistoryResidentKey], windowStart: Int, nativeStamp: PassiveLazyPrependStamp) {
            self.source = source
            self.scope = scope
            self.bridge = bridge
            self.rawKeys = rawKeys
            self.windowStart = windowStart
            self.nativeStamp = nativeStamp
        }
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
                                           rawKeys: [PassiveVisualHistoryResidentKey], start: Int) -> Plan? {
        do {
            guard let opening = try source.open(scope: scope),
                  let navigation = try source.prepareOrdinaryNavigation(opening: opening, currentScope: scope,
                      residentSuffix: rawKeys, residentWindowStart: start, rowLimit: ChatWindowLogic.pageSize)
            else { return nil }
            return .init(opening: opening, navigation: navigation)
        } catch {
            return nil
        }
    }

    /// - Input: exact metadata receipt, actual visible page reservation and current-owner guard.
    /// - Output: the existing ordinary local page applies only after verified returned IDs and native ownership.
    /// - What: all newly resident rows use the original MessageRow actions;
    ///   neither a read-only substitute nor remote seek is introduced.
    /// - Dependencies: strict source authorizer and actual native pre-apply hook.
    @discardableResult
    package static func apply(_ plan: Plan, receipt: PassiveVisualHistoryOrdinaryNavigationReceipt,
                              capture: Capture, store: MessageStore, native: PassiveLazyPrependRuntime,
                              requestID: UUID, isCurrent: @escaping @MainActor (Bool) -> Bool) async -> Bool {
        guard isCurrent(false), native.hasExactDirectPage(requestID, armed: false),
              (try? capture.source.isCurrent(opening: plan.opening, currentScope: capture.scope)) == true // best-effort: unreadable or stale local epoch denies this page
        else {
            native.finishPage(requestID: requestID, applied: false)
            return false
        }
        let applied = await store.loadOlderFromDatabaseInBackground(
            sessionId: capture.scope.owner.chatID, pageSize: receipt.rowCount, ordinaryNavigationReceipt: receipt,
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
        return applied
    }
}
