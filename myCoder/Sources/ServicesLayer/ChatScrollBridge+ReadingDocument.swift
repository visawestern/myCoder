import AppKit
import Foundation

extension ChatScrollBridge {
    package struct ReadingGeometry: Equatable, Sendable {
        package let document: ChatScrollTracking.ReadingDocument
        package let documentSize: CGSize
        package let viewportSize: CGSize
        package let offsetY: CGFloat
    }

    /// - Input: the exact activated reader owner and mount token.
    /// - Output: only its live native document/clip dimensions and vertical offset.
    /// - What: validate the real local attachment without exposing native view handles.
    /// - Dependencies: current reading document, unchanged native identity and clip.
    package func readingGeometry(owner: AnyObject, mountID: UUID) -> ReadingGeometry? {
        guard let receipt = readingDocument(owner: owner, mountID: mountID),
              let scroll = passiveBoundScrollView, let document = scroll.documentView,
              ObjectIdentifier(document) == receipt.document else { return nil }
        let clip = scroll.contentView
        return .init(document: receipt, documentSize: document.frame.size,
                     viewportSize: clip.bounds.size, offsetY: clip.bounds.origin.y)
    }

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
