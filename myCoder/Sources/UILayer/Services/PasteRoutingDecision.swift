import AppKit

import MyCoderCore
import MyCoderStorage
package enum PasteResponderKind {
    /// Chat prompt view that imports attachments and pastes text on its own.
    case attachmentTextView
    /// Regular NSTextView (e.g. the empty-state prompt) that pastes text natively.
    case plainTextView
    /// NSTextField or a field editor backing one (search fields, forms).
    case textField
    case other
}

/// Decides whether the global Cmd+V monitor should stay out of the way and let
/// the focused control handle paste through the normal responder chain.
package enum PasteRoutingDecision {

    /// - Input: `responder` — первый респондер.
    /// - Output: вид получателя вставки.
    /// - What: различает attachment-вью, field editor, NSTextView и NSTextField.
    /// - Dependencies: `AttachmentPasteTextView`, `PasteResponderKind`.
    package static func kind(of responder: AnyObject?) -> PasteResponderKind {
        if responder is AttachmentPasteTextView { return .attachmentTextView }
        if let textView = responder as? NSTextView {
            return textView.isFieldEditor ? .textField : .plainTextView
        }
        if responder is NSTextField { return .textField }
        return .other
    }

    /// - Input: вид получателя и есть ли вложения в буфере.
    /// - Output: true, если вставку отдать системе как есть.
    /// - What: attachment/textField всегда pass-through, plain text view — только без вложений.
    /// - Dependencies: `PasteResponderKind`.
    package static func shouldPassThrough(responder: PasteResponderKind, pasteboardHasAttachments: Bool) -> Bool {
        switch responder {
        case .attachmentTextView, .textField:
            return true
        case .plainTextView:
            return !pasteboardHasAttachments
        case .other:
            return false
        }
    }
}
