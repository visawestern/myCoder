import Foundation
import MyCoderCore
import MyCoderStorage

/// Pure decision about which thinking-effort value may be injected into a
/// web chat. Kept out of the driver so it can be tested without a browser.
package enum WebChatEffortSelection {
    /// Resolves the effort to inject for the current model.
    ///
    /// - Input: persisted effort, all discovered models and the selected name.
    /// - Output: an effort to inject, or nil when it is unverified.
    /// - What: before any live profile exists, keeps the legacy persisted
    ///   effort (catalog has a universal control); once profiles exist, an
    ///   undetected model or an effort the model does not expose is rejected
    ///   instead of inheriting another model's setting.
    /// - Dependencies: none (`WebProviderModel.availableEfforts` is data).
    package static func resolve(configured: WebEffort,
                        discoveredModels: [WebProviderModel],
                        selectedModelName: String) -> WebEffort? {
        guard !discoveredModels.isEmpty else { return configured }
        guard let selected = discoveredModels.first(where: { $0.name == selectedModelName }) else {
            return nil
        }
        return selected.availableEfforts.contains(configured) ? configured : nil
    }

    /// Parses the catalog's comma-separated effort dropdown selectors.
    ///
    /// - Input: raw catalog value (may be nil).
    /// - Output: trimmed, non-empty selectors in catalog order.
    /// - What: splits on commas and drops whitespace-only entries, so a
    ///   malformed catalog value cannot produce a blind `click("")`.
    /// - Dependencies: none.
    package static func dropdownSelectors(from raw: String?) -> [String] {
        (raw?.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        } ?? []).filter { !$0.isEmpty }
    }
}
