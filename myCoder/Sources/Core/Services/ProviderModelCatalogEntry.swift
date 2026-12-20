import Foundation

/// A model identifier and its metadata from a provider's /models response.
package struct ProviderModelCatalogEntry: Sendable {
    package let id: String
    package let fields: [String: JSONValue]
    /// Legacy name-only entries in data may supply a cap for a manually
    /// configured model, but do not turn a malformed model list into discovery.
    package let isAdvertised: Bool

    /// - Input: provider response bytes.
    /// - Output: valid entries ordered from lowest to highest metadata priority.
    /// - What: matches discovery IDs and output caps, prefers direct data IDs
    ///   for duplicate caps, and never strips a prefix from a direct wire ID.
    /// - Dependencies: `JSONValue`, `normalizedAlternateName`, `nonEmpty`.
    package static func entries(from body: Data) -> [Self] {
        guard let root = JSONValue.parsedIfJSON(body) else { return [] }
        var metadataOnly: [Self] = [], direct: [Self] = []
        for fields in (root["data"]?.arrayValue ?? []).compactMap(\.objectValue) {
            let rawID = fields["id"]?.stringValue
            if let id = nonEmpty(rawID) {
                direct.append(Self(id: id, fields: fields, isAdvertised: true))
            } else if rawID == nil, let alias = normalizedAlternateName(fields["name"]?.stringValue) {
                metadataOnly.append(Self(id: alias, fields: fields, isAdvertised: false))
            }
        }

        let alternate: [Self] = (root["models"]?.arrayValue ?? []).compactMap(\.objectValue).compactMap { fields in
            let rawID = nonEmpty(fields["id"]?.stringValue) ?? fields["name"]?.stringValue
            guard let id = normalizedAlternateName(rawID) else { return nil }
            return Self(id: id, fields: fields, isAdvertised: true)
        }
        return metadataOnly + alternate + direct
    }

    /// - Input: alternate catalog name or legacy metadata alias.
    /// - Output: model identifier, or nil for a missing or empty name.
    /// - What: removes the optional resource-name prefix after trimming.
    /// - Dependencies: `nonEmpty`.
    private static func normalizedAlternateName(_ value: String?) -> String? {
        guard let name = nonEmpty(value) else { return nil }
        let prefix = "models/"
        return name.hasPrefix(prefix) ? nonEmpty(String(name.dropFirst(prefix.count))) : name
    }

    /// - Input: optional value from the wire.
    /// - Output: nonblank value.
    /// - What: trims outer whitespace without altering provider IDs otherwise.
    /// - Dependencies: `Foundation`.
    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
