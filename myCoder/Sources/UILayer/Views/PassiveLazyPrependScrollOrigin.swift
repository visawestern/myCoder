import MyCoderServices

/// Passive identity of the native scroller already proven by a lazy row marker.
/// No payload, command route, or active scroll target is retained here.
@MainActor
struct PassiveLazyPrependScrollOrigin {
    let handle: PassiveChatScrollHandle
    private let attachment: PassiveChatScrollReceipt?
    private let mapping: ChatScrollPrependMapping

    init?(handle: PassiveChatScrollHandle, mapping: ChatScrollPrependMapping) {
        let attachment = handle.attachmentReceipt()
        guard handle.acceptsCurrent(attachment, expectedMapping: mapping) else { return nil }
        self.handle = handle
        self.attachment = attachment
        self.mapping = mapping
    }

    /// - Input: the runtime's still-bound handle.
    /// - Output: true only while the same native reader and mapping still own this page.
    /// - What: a scene UUID cannot authorize a different clip or remounted reader.
    /// - Dependencies: exact handle, opaque attachment and native row mapping.
    func isCurrent(boundHandle: PassiveChatScrollHandle?) -> Bool {
        boundHandle === handle && handle.acceptsCurrent(attachment, expectedMapping: mapping)
    }

    /// - Input: exact current runtime handle.
    /// - Output: true only when this owned mapping has no live legacy compensation.
    /// - What: an unknown mapping vetoes; another scene's reservation is never consulted.
    /// - Dependencies: current native ownership and existing local expiry.
    func hasNoLiveStock(boundHandle: PassiveChatScrollHandle?) -> Bool {
        isCurrent(boundHandle: boundHandle) && !handle.hasLiveStockAnchor()
    }
}
