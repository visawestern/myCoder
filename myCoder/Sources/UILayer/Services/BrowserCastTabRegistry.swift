import Foundation

/// Provider/project/chat are the ownership scope; URL and display name
/// are deliberately not part of identity. nil identifies the legacy default.
package struct BrowserCastTabIdentity: Hashable, Sendable {
    package let provider: String
    package let project: String
    package let chat: String
    package let tab: UUID?

    /// - Input: existing ownership scope and an optional explicit tab ID.
    /// - Output: immutable tab identity.
    /// - What: distinguishes sibling tabs without replacing the default key.
    /// - Dependencies: Foundation UUID.
    package init(provider: String, project: String, chat: String, tab: UUID?) {
        self.provider = provider
        self.project = project
        self.chat = chat
        self.tab = tab
    }

    /// - Input: another tab identity.
    /// - Output: whether both are owned by the same provider/project/chat.
    /// - What: scopes selection lists without collapsing sibling tabs.
    /// - Dependencies: none.
    package func sharesOwner(with other: Self) -> Bool {
        provider == other.provider && project == other.project && chat == other.chat
    }

    /// - Input: none.
    /// - Output: non-default browser key, or nil for the existing bridge key.
    /// - What: component encoding prevents ambiguity when IDs contain separators.
    /// - Dependencies: Foundation Data.
    package var explicitBridgeKey: String? {
        guard let tab else { return nil }
        let scope = [provider, project, chat].map { Data($0.utf8).base64EncodedString() }
        return (["mycoder-tab-v1"] + scope + [tab.uuidString]).joined(separator: "|")
    }
}

/// Pure tab/controller ownership: selecting a tab is not a request to
/// start capture. The caller applies start/stop only to the returned controller.
package struct BrowserCastTabRegistry<Resource> {
    private struct Entry {
        let resource: Resource
        var isCasting = false
    }

    private var entries: [BrowserCastTabIdentity: Entry] = [:]
    private var orderedExtraTabs: [BrowserCastTabIdentity] = []
    private let extraTabLimit: Int
    package private(set) var selected: BrowserCastTabIdentity?

    package init(extraTabLimit: Int = 8) {
        self.extraTabLimit = max(0, extraTabLimit)
    }

    /// - Input: exact tab identity.
    /// - Output: removed resource, if present.
    /// - What: retires only that identity and releases one slot for an extra tab.
    /// - Dependencies: entries, orderedExtraTabs.
    @discardableResult
    package mutating func remove(_ tab: BrowserCastTabIdentity) -> Resource? {
        guard let entry = entries.removeValue(forKey: tab) else { return nil }
        orderedExtraTabs.removeAll { $0 == tab }
        if selected == tab { selected = nil }
        return entry.resource
    }

    package var canAddTab: Bool { orderedExtraTabs.count < extraTabLimit }

    /// - Input: owner of the selected tab.
    /// - Output: explicit tabs belonging to that owner, in creation order.
    /// - What: the default tab is implicit and does not use an extra slot.
    /// - Dependencies: BrowserCastTabIdentity.
    package func extraTabs(ownedBy owner: BrowserCastTabIdentity) -> [BrowserCastTabIdentity] {
        orderedExtraTabs.filter { $0.sharesOwner(with: owner) }
    }

    /// - Input: tab to show (nil hides the selection), lazy resource maker.
    /// - Output: that tab's resource (nil hides it).
    /// - What: reuses the exact tab without starting/stopping any capture.
    /// - Dependencies: BrowserCastTabIdentity.
    package mutating func select(_ tab: BrowserCastTabIdentity?, make: () -> Resource) -> Resource? {
        guard let tab else {
            selected = nil
            return nil
        }
        if let existing = entries[tab] {
            selected = tab
            return existing.resource
        }
        guard tab.tab == nil || canAddTab else { return nil }
        let resource = make()
        entries[tab] = Entry(resource: resource)
        if tab.tab != nil { orderedExtraTabs.append(tab) }
        selected = tab
        return resource
    }

    /// - Input: predicate for an idle default resource (no pending operation).
    /// - Output: none.
    /// - What: discard only unselected inactive default handles. The browser
    ///   session and all registered extra/active tabs remain untouched.
    /// - Dependencies: BrowserCastTabIdentity.
    package mutating func discardIdleDefaults(when canDiscard: (Resource) -> Bool) {
        entries = entries.filter { key, entry in
            key == selected || key.tab != nil || entry.isCasting || !canDiscard(entry.resource)
        }
    }

    /// - Input: exact ownership/identity.
    /// - Output: existing resource, never synthesized on lookup.
    /// - What: subscript is independent from which tab is visible.
    /// - Dependencies: BrowserCastTabIdentity.
    package subscript(_ tab: BrowserCastTabIdentity) -> Resource? {
        entries[tab]?.resource
    }

    /// - Input: exact ownership/identity.
    /// - Output: whether explicit capture is active for this tab.
    /// - What: reports false for unknown and stopped tabs.
    /// - Dependencies: BrowserCastTabIdentity.
    package func isCasting(_ tab: BrowserCastTabIdentity) -> Bool {
        entries[tab]?.isCasting == true
    }

    /// - Input: requested capture flag and full tab identity.
    /// - Output: the only resource affected, or nil for an unknown/no-op request.
    /// - What: one tab's command cannot create a page or alter any sibling.
    /// - Dependencies: BrowserCastTabIdentity.
    package mutating func setCasting(_ active: Bool, tab: BrowserCastTabIdentity) -> Resource? {
        guard var entry = entries[tab], entry.isCasting != active else { return nil }
        entry.isCasting = active
        entries[tab] = entry
        return entry.resource
    }
}
