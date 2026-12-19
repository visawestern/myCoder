import Foundation

/// Read-only legacy configuration rows are not rewritten by active provider edits.
package enum ArchivedProviderRows {
    /// - Input: original and proposed JSON lists; key that identifies the provider type.
    /// - Output: proposed live rows and untouched archived objects; nil for unreadable lists.
    /// - What: preserves even unknown fields without resurrecting removed active providers.
    /// - Dependencies: Foundation JSONSerialization.
    package static func preserving(previous: Data?, proposed: Data, typeKey: String,
                                   active: (String) -> Bool) -> Data? {
        guard let previous else { return proposed }
        guard let old = try? JSONSerialization.jsonObject(with: previous) as? [Any],
              let new = try? JSONSerialization.jsonObject(with: proposed) as? [[String: Any]]
        else { return nil }
        let archived = old.filter { item in
            guard let row = item as? [String: Any], let tag = row[typeKey] as? String else { return true }
            return !active(tag)
        }
        guard !archived.isEmpty else { return proposed }
        let archivedIDs = Set(archived.compactMap { ($0 as? [String: Any])?["id"] as? String })
        let updated = new.filter { row in
            guard let id = row["id"] as? String else { return false }
            return !archivedIDs.contains(id)
        }
        return try? JSONSerialization.data(withJSONObject: (updated as [Any]) + archived)
    }
}
