import Foundation

/// A route label retained from the original saved project/chat and selected
/// tab, not from a later visible browser. Key bytes are an eligibility check,
/// not proof of an existing bridge's provenance or permission to execute.
package struct CapturedBrowserTabKey: Equatable, Sendable {
    package let providerBytes: Data
    package let projectBytes: Data
    package let chatBytes: Data
    package let tabID: UUID?
    package let keyBytes: Data

    /// - Input: the exact originally known provider/project/chat and optional sibling tab.
    /// - Output: the corresponding existing wire key, or nil for an ambiguous legacy default.
    /// - What: keep the normal default namespace only for unambiguous components, never invent a replacement tab.
    /// - Dependencies: existing explicit-tab encoding and legacy default key convention.
    package init?(providerID: String, projectID: String, chatID: String, tabID: UUID?) {
        let parts = [providerID, projectID, chatID].map { Data($0.utf8) }
        guard parts.allSatisfy({ !$0.isEmpty && !$0.contains(0) && $0.count <= 4_096 }) else { return nil }
        let key: String
        if let tabID {
            key = (["mycoder-tab-v1"] + parts.map { $0.base64EncodedString() } + [tabID.uuidString])
                .joined(separator: "|")
        } else {
            // A raw delimiter-bearing tuple cannot prove which default tab it names.
            // Do not switch an existing owner to a new key implicitly.
            guard parts.allSatisfy({ !$0.contains(0x7C) }) else { return nil }
            key = AntiBrowserTabManager.makeKey(providerID: providerID, projectID: projectID, chatID: chatID)
        }
        self.providerBytes = parts[0]
        self.projectBytes = parts[1]
        self.chatBytes = parts[2]
        self.tabID = tabID
        self.keyBytes = Data(key.utf8)
    }

    package var wireKey: String { String(decoding: keyBytes, as: UTF8.self) }

    /// - Input: actual session of the original dispatched turn, not the selected chat.
    /// - Output: the wire key only if the captured chat still matches byte-for-byte.
    /// - What: a copied route cannot retarget a different turn's browser.
    /// - Dependencies: exact UTF-8 session bytes.
    package func wireKey(forSession sessionID: String?) -> String? {
        guard let sessionID, chatBytes == Data(sessionID.utf8) else { return nil }
        return wireKey
    }

    /// - Input: exact browser bridge's actual key.
    /// - Output: true only for the original wire bytes.
    /// - What: Swift String's normalization equality is not an owner witness.
    /// - Dependencies: Data and UTF-8.
    package func matches(wireKey: String) -> Bool { keyBytes == Data(wireKey.utf8) }

    /// - Input: lookup and creation ports for the caller's authorized browser namespace.
    /// - Output: an exact-key bridge or denial; no second lookup/fallback on an alias.
    /// - What: if a legacy String cache finds an equivalent-looking foreign entry, refuse rather than reuse it.
    /// - Dependencies: byte-exact actual-key receipt and the existing bridge lifetime.
    package func resolve<Bridge>(lookup: (String) -> Bridge?, actualKey: (Bridge) -> String,
                                 create: (String) -> Bridge) -> Bridge? {
        let bridge = lookup(wireKey) ?? create(wireKey)
        return matches(wireKey: actualKey(bridge)) ? bridge : nil
    }
}
