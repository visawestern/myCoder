import MyCoderCore
import MyCoderServices

extension RenderedTextViewPool {
    /// Existing pool removal count plus only exact receipts from the same live lease.
    @MainActor
    package final class DetachedRowRelease {
        package let releasedViewCount: Int
        package let scopedRows: [PassiveTextPoolRowReceipt]
        private let issuedAuthorization: PassiveTextPoolSceneReturnAuthorization
        private var claimed = false

        fileprivate init(count: Int, scopedRows: [PassiveTextPoolRowReceipt],
                         authorization: PassiveTextPoolSceneReturnAuthorization) {
            releasedViewCount = count
            self.scopedRows = scopedRows
            issuedAuthorization = authorization
        }

        /// - Input: current pool, display and scene authorization.
        /// - Output: one claim of actual removed scoped rows for the exact live display, or nil.
        /// - What: prevents stale, foreign, or reused receipt from authorizing derived eviction.
        /// - Dependencies: weak scene return authorization, exact row receipt.
        package func claimScopedRows(for pool: RenderedTextViewPool, display: ChatTurnDisplayPolicy.Owner,
                                     authorization: PassiveTextPoolSceneReturnAuthorization)
            -> [PassiveTextPoolRowReceipt]? {
            guard !claimed, authorization.ownerID == display.windowID,
                  authorization.isAuthorized(for: pool, matching: issuedAuthorization),
                  !scopedRows.isEmpty, releasedViewCount >= scopedRows.count,
                  scopedRows.allSatisfy({
                      $0.display == display && $0.display.chatID.utf8.elementsEqual(display.chatID.utf8)
                          && !$0.messageID.isEmpty
                  }) else { return nil }
            claimed = true
            return scopedRows
        }
    }

    /// - Input: exact already-authorized idle rows, detached cutoff and live scene authorization.
    /// - Output: removal count and actual scoped native receipts, with no view references.
    /// - What: wraps only the pool's real removals; never infers row IDs from a count.
    /// - Dependencies: releaseScopedDetachedRows.
    package func releaseDetachedRows(display: ChatTurnDisplayPolicy.Owner, authorizedMessageIDs: Set<String>,
                                     returnedAtOrBefore cutoff: ContinuousClock.Instant,
                                     authorization: PassiveTextPoolSceneReturnAuthorization,
                                     requireMatchingSceneLease: Bool = false,
                                     requireRepresentableReturn: Bool = false) -> DetachedRowRelease {
        let removal = releaseScopedDetachedRows(display: display, authorizedMessageIDs: authorizedMessageIDs,
                                                returnedAtOrBefore: cutoff, authorization: authorization,
                                                requireMatchingSceneLease: requireMatchingSceneLease,
                                                requireRepresentableReturn: requireRepresentableReturn)
        return .init(count: removal.count, scopedRows: removal.scopedRows, authorization: authorization)
    }
}
