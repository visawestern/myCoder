import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

@MainActor
@Suite("Edit Shortcuts")
struct EditShortcutsTests {

    @Test("Edit menu replacement keeps Select All (Cmd+A)")
    func selectAllPresentInEditMenu() throws {
        let app = try sourceText("myCoder/Sources/AppEntry/MyCoderApp.swift")
        // Replacing .pasteboard drops the standard Select All item; it must be re-added,
        // otherwise Cmd+A is dead in every text field.
        #expect(app.contains("Select All"))
        #expect(app.contains(#"keyboardShortcut("a", modifiers: .command)"#))
        #expect(app.contains("selectAll"))
    }

    @Test("Cut/Copy/Paste remain wired after menu replacement")
    func cutCopyPasteRemain() throws {
        let app = try sourceText("myCoder/Sources/AppEntry/MyCoderApp.swift")
        #expect(app.contains(#"keyboardShortcut("x", modifiers: .command)"#))
        #expect(app.contains(#"keyboardShortcut("c", modifiers: .command)"#))
        #expect(app.contains(#"keyboardShortcut("v", modifiers: .command)"#))
    }

    @Test("Prompt text views enable undo (Cmd+Z)")
    func promptTextViewsAllowUndo() throws {
        let zeroInset = try sourceText("myCoder/Sources/UILayer/Views/Components/ZeroInsetTextField.swift")
        #expect(zeroInset.contains("allowsUndo = true"))

        let pasteAware = try sourceText("myCoder/Sources/UILayer/Views/Components/PasteAwareTextField.swift")
        #expect(pasteAware.contains("allowsUndo = true"))
    }

    private func sourceText(_ relativePath: String) throws -> String {
        try RepoRoot.sourceText(relativePath)
    }
}
