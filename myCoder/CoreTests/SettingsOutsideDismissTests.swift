import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

@MainActor
@Suite("Settings Outside Dismiss")
struct SettingsOutsideDismissTests {

    @Test("Settings is presented as an overlay, not a modal sheet")
    func settingsIsOverlay() throws {
        let source = try sourceText("myCoder/Sources/UILayer/Views/ContentView.swift")
        #expect(!source.contains(".sheet(isPresented: $appState.showSettings)"))
        let attachment = #"\.overlay\s*\{\s*settingsOverlay\s*\}"#
        #expect(source.range(of: attachment, options: .regularExpression) != nil)
    }

    @Test("Clicking the dimmed backdrop closes settings")
    func backdropTapCloses() throws {
        let source = try sourceText("myCoder/Sources/UILayer/Views/ContentView.swift")
        #expect(source.contains("onTapGesture { appState.showSettings = false }"))
    }

    @Test("Escape still closes settings after leaving sheet presentation")
    func escapeCloses() throws {
        let source = try sourceText("myCoder/Sources/UILayer/Views/ContentView.swift")
        let dismissal = #"\bButton\(""\)\s*\{\s*appState\.showSettings\s*=\s*false\s*\}\s*\.keyboardShortcut\(\.cancelAction\)"#
        #expect(source.range(of: dismissal, options: .regularExpression) != nil)
    }

    private func sourceText(_ relativePath: String) throws -> String {
        try RepoRoot.sourceText(relativePath)
    }
}
