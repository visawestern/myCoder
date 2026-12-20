import Foundation

/// Local settings-card state only. No quota accounting or transport lives here.
package struct ProviderQuotaCardPresentation {
    package struct Scope: Equatable, Sendable {
        package let providerID: String
        private let gate: QuotaGate

        package init(providerID: String, gate: QuotaGate) {
            self.providerID = providerID
            self.gate = gate
        }

        package static func == (lhs: Scope, rhs: Scope) -> Bool {
            lhs.providerID == rhs.providerID && lhs.gate === rhs.gate
        }
    }

    package struct Refresh: Equatable, Sendable {
        fileprivate let scope: Scope
        fileprivate let nonce: UUID
    }

    private var current: Refresh?
    private var window: QuotaGate.ProviderQuotaWindow?

    package init() {}

    /// - Input: selected provider and gate.
    /// - Output: identity of this refresh.
    /// - What: retires the prior sample and its expiry callback.
    /// - Dependencies: `Refresh`.
    package mutating func begin(_ scope: Scope) -> Refresh {
        let refresh = Refresh(scope: scope, nonce: UUID())
        current = refresh
        window = nil
        return refresh
    }

    /// - Input: sampled window, its refresh identity, and the receipt time.
    /// - Output: one local wait duration, or nil for stale or absent data.
    /// - What: accepts only a live, matching window for the latest refresh.
    /// - Dependencies: `QuotaGate.ProviderQuotaWindow`.
    package mutating func receive(_ sample: QuotaGate.ProviderQuotaWindow?,
                                  for refresh: Refresh, now: Date) -> TimeInterval? {
        guard current == refresh, let sample, sample.providerID == refresh.scope.providerID else { return nil }
        let remaining = sample.expiresAt.timeIntervalSince(now)
        guard remaining.isFinite, remaining > 0, remaining <= QuotaGateLogic.windowSeconds else { return nil }
        window = sample
        return remaining
    }

    /// - Input: visible provider/gate scope and current time.
    /// - Output: the still-current local window, if known.
    /// - What: also hides expired data when the view redraws before its wait resumes.
    /// - Dependencies: `QuotaGate.ProviderQuotaWindow`.
    package func window(for scope: Scope, now: Date) -> QuotaGate.ProviderQuotaWindow? {
        guard current?.scope == scope, let window, window.expiresAt > now else { return nil }
        return window
    }

    /// - Input: identity carried by the completed local expiry wait.
    /// - Output: none.
    /// - What: a stale timer cannot remove a newer provider or gate's sample.
    /// - Dependencies: `Refresh`.
    package mutating func expire(_ refresh: Refresh) {
        guard current == refresh else { return }
        window = nil
    }

    /// - Input: duration until the sampled local window expires.
    /// - Output: true only when the single local wait completes without cancellation.
    /// - What: no polling, new lookup, or provider communication.
    /// - Dependencies: `Task.sleep(for:)`.
    package static func waitForExpiry(after seconds: TimeInterval) async -> Bool {
        guard seconds.isFinite, seconds > 0, seconds <= QuotaGateLogic.windowSeconds else { return false }
        do { try await Task.sleep(for: .seconds(seconds)) }
        catch { return false }
        return !Task.isCancelled
    }
}
