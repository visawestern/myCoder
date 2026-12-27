import AppKit
import Foundation

extension ChatScrollBridge {
    /// - Input: exact mounted reader owner and mount token.
    /// - Output: the actually bound and activated reader's document, or nil.
    /// - What: no diagnostic scan/fallback or preregistration focus.
    /// - Dependencies: bound scroll, valid callbacks and one native observer epoch.
    package func readingDocument(owner: AnyObject, mountID: UUID) -> ChatScrollTracking.ReadingDocument? {
        guard let scroll = passiveBoundScrollView, let callbacks = presentationBindings.callbacks(for: scroll),
              callbacks.owner === owner, callbacks.mountID == mountID,
              let window = scroll.window, let document = scroll.documentView,
              document.window === window else { return nil }
        return .init(binding: bindingEpoch, document: ObjectIdentifier(document))
    }
}
