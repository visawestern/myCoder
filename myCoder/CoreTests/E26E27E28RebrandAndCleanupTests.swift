import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

/// Round 23 (E26/E27/E28 — Раздел 13 п.7/п.11 + Раздел 1 п.7 + clean-slate rule):
/// user-facing "MiMo" brand strings must be gone, the overview sheet must not
/// be titled "Workspaces", and dead production code must be removed, not kept.
/// Commit-message behavior is covered separately by CommitMessageComposerTests.
@MainActor
@Suite("E26/E27/E28 — rebrand strings, overview title, dead code (Round 23)")
struct E26E27E28RebrandAndCleanupTests {

    // MARK: - E26 (Раздел 13 п.11): user-facing MiMo brand strings

    /// Concatenates SettingsView.swift + every file under Sources/Views/Settings/
    /// so a rebrand check survives the Round 27 split (code moved out of the
    /// monolithic file into the Settings/ folder).
    private static func settingsSources() throws -> String {
        try RepoRoot.settingsSourceText
    }

    @Test("no 'MiMo Agent' command-file copy remains in Settings")
    func noMiMoAgentCopy() throws {
        let s = try Self.settingsSources()
        #expect(!s.contains("Manage MiMo Agent"),
                "Settings still shows the pre-rebrand 'Manage MiMo Agent …' copy")
    }

    @Test("local provider description no longer names MiMo CLI/Serve")
    func noMiMoCLIServeCopy() throws {
        let s = try Self.settingsSources()
        #expect(!s.contains("MiMo CLI/Serve"),
                "Settings still advertises the old 'MiMo CLI/Serve' brand")
    }

    // MARK: - E27 (Раздел 13 п.7): overview sheet title

    @Test("workspace overview sheet is not titled 'Workspaces'")
    func overviewSheetNotTitledWorkspaces() throws {
        let s = try RepoRoot.sidebarSourceText
        // Match the first header inside the actual sheet, not a title elsewhere in the sidebar.
        let title = #"(?ms)\bstruct\s+WorkspacesOverviewSheet\s*:\s*View\s*\{(?:(?!^}|\bHStack\b).)*\bHStack\s*\{\s*Text\s*\(\s*L\.t\s*\(\s*AppLocalizationKey\.locOverview\s*\)\s*\)"#
        #expect(s.range(of: title, options: .regularExpression) != nil,
                "WorkspacesOverviewSheet should display the localized Overview title")
        let oldTitle = #"\bText\s*\(\s*"Workspaces"\s*\)"#
        #expect(s.range(of: oldTitle, options: .regularExpression) == nil,
                "SidebarView still titles the overview sheet 'Workspaces'")
    }

    // MARK: - E28 (Раздел 1 п.7 / clean-slate): dead production code

    @Test("no dead neutralizeServeBranding production code remains")
    func noNeutralizeServeBrandingDeadCode() throws {
        let s = try RepoRoot.sourceText("myCoder/Sources/Core/Services/LocalProviderConfig.swift")
        #expect(!s.contains("neutralizeServeBranding"),
                "neutralizeServeBranding is defined but never called — dead code must be removed")
    }
}
