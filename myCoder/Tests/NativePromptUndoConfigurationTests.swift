import AppKit
import SwiftUI
import Testing
@testable import MyCoderServices
@testable import MyCoderUI

@MainActor
@Suite("Native prompt undo configuration")
struct NativePromptUndoConfigurationTests {
    @Test("Multiline prompt enables native undo")
    func multilinePromptEnablesUndo() throws {
        let text = "First line\nSecond line"
        try assertUndoEnabled(
            in: ZeroInsetTextField(text: .constant(text), placeholder: "Prompt", multiline: true),
            editorType: ZeroInsetTextView.self, text: text
        )
    }

    @Test("Attachment-aware editor enables native undo")
    func attachmentAwareEditorEnablesUndo() throws {
        let text = "Attachment-aware test draft"
        try assertUndoEnabled(
            in: PasteAwareMessageTextField(
                attachmentStore: MessageAttachmentStore(), text: .constant(text), placeholder: "Prompt",
                requestFocus: false, focusRequest: -1
            ),
            editorType: AttachmentPasteTextView.self, text: text
        )
    }

    // Inspect the mounted editor without a window, key commands or clipboard operations.
    private func assertUndoEnabled<V: View, Editor: NSTextView>(
        in view: V, editorType _: Editor.Type, text: String
    ) throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 80)
        host.layoutSubtreeIfNeeded()
        _ = host.fittingSize
        host.layoutSubtreeIfNeeded()

        #expect(host.window == nil)
        let editors = descendants(of: host).compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }
        try #require(editors.count == 1)
        let editor = try #require(editors.first)
        #expect(editor is Editor)
        #expect(editor.string == text)
        #expect(editor.isEditable)
        #expect(editor.allowsUndo)
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
