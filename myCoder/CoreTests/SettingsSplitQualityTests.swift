import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

/// Round 28 (Settings split quality): the monolithic SettingsView.swift was
/// split into myCoder/Sources/Views/Settings/ (Round 27). These source-inspection
/// tests guard the split's invariants:
///   1. the shared `emptyState` helper is defined ONCE, not copy-pasted into
///      every Settings sub-view;
///   2. no dead/unreferenced state variables were carried over by the split.
@MainActor
@Suite("Settings Split Quality")
struct SettingsSplitQualityTests {

    private static func settingsSwiftSources() throws -> [URL: String] {
        try RepoRoot.swiftSourceTexts(in: "myCoder/Sources/UILayer/Views/Settings")
    }

    @Test("the shared emptyState helper is defined exactly once in the root SettingsView.swift, never duplicated in the Settings folder")
    func emptyStateDefinedOnce() throws {
        // The shared helper must live in the root file (where SettingsCard and
        // SettingsRow live) and must NOT be re-declared per sub-view.
        let root = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/SettingsView.swift")
        let rootPattern = try Regex(#"\bfunc\s+settingsEmptyState\s*\("#)
        let rootDefs = root.matches(of: rootPattern).count
        #expect(rootDefs == 1,
                "settingsEmptyState must be defined exactly once in SettingsView.swift (found \(rootDefs))")

        let sources = try Self.settingsSwiftSources()
        let folderPattern = try Regex(#"\bfunc\s+(?:settingsEmptyState|emptyState)\s*\("#)
        var folderDefs: [String] = []
        for (url, content) in sources {
            if content.firstMatch(of: folderPattern) != nil {
                folderDefs.append(url.lastPathComponent)
            }
        }
        #expect(folderDefs.isEmpty,
                "emptyState is still defined in the Settings folder: \(folderDefs) — must live only in SettingsView.swift")
    }

    @Test("no dead selectedProjectFilter state survives the split")
    func noDeadSelectedProjectFilter() throws {
        let sources = try Self.settingsSwiftSources()
        let identifier = try Regex(#"\bselectedProjectFilter\b"#)
        for (url, content) in sources {
            // Count complete identifiers, not longer names with the same prefix.
            // This is a lexical check, not Swift reference analysis.
            let uses = content.matches(of: identifier).count
            #expect(uses != 1,
                    "\(url.lastPathComponent) references selectedProjectFilter \(uses) time(s) — a @State var used only at its declaration is dead")
        }
    }
}
