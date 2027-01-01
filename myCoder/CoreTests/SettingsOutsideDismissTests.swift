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

    private func sourceText(_ relativePath: String) throws -> String {
        try RepoRoot.sourceText(relativePath)
    }
}
