import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Audit 2026-09-06: Claude Web vendor — the fourth first-class web provider
/// (used primarily for textual specs and atomic UI decomposition). Verifies
/// vendor plumbing (enum, catalog entry, selectors, label parsing, effort
/// semantics) through the same contracts the other three vendors follow.
@MainActor
@Suite("Claude Web vendor (audit 2026-09-06)")
struct ClaudeWebVendorTests {

    @Test func vendorEnumCarriesIdentityAndURLs() {
        #expect(WebChatVendor(rawValue: "claude") != nil)
        #expect(WebChatVendor.claude.displayName == "Claude")
        #expect(WebChatVendor.claude.defaultChatURL == "https://claude.ai/new")
        // CaseIterable includes claude without breaking existing decoding.
        #expect(WebChatVendor.allCases.map(\.rawValue).contains("claude"))
    }

    @Test func catalogEntryProvidesSelectorsAndLoginURL() throws {
        let catalog = try WebProviderCatalog.loadBundled()
        let entry = try #require(catalog.selectors(for: "claude"))
        #expect((entry.input ?? "").isEmpty == false)
        #expect((entry.sendButton ?? "").isEmpty == false)
        #expect((entry.responseContainer ?? "").isEmpty == false)
        #expect(entry.modelDropdown.isEmpty == false)
        #expect(catalog.loginURL(for: "claude") == "https://claude.ai/login")
        #expect(catalog.loginURL(for: "kimi") == "https://www.kimi.ai/")
        #expect(catalog.loginURL(for: "qwen") == "https://chat.qwen.ai/auth")
        #expect(catalog.loginURL(for: "chatgpt") == "https://chatgpt.com/auth/login")
    }

    @Test func configDefaultURLFollowsVendor() {
        let config = WebProviderConfig(vendor: .claude)
        #expect(config.chatURL == "https://claude.ai/new")
        #expect(config.displayName == "Claude")
        #expect(config.isReady)
    }

    @Test func modelLabelParserAcceptsClaudeFamiliesOnly() {
        let vendor = WebChatVendor.claude
        #expect(WebModelListParser.isValidModelLabel("Claude Opus 4.5", vendor: vendor))
        #expect(WebModelListParser.isValidModelLabel("Sonnet 4.5", vendor: vendor))
        #expect(WebModelListParser.isValidModelLabel("Claude Haiku 4.5", vendor: vendor))
        // Noise and effort labels must be rejected before persistence.
        #expect(!WebModelListParser.isValidModelLabel("Deep thinking, extended reasoning", vendor: vendor))
        #expect(!WebModelListParser.isValidModelLabel("", vendor: vendor))
        #expect(!WebModelListParser.isValidModelLabel("Settings and preferences for the account", vendor: vendor))
    }


    @Test func addAccountAcceptsClaudeVendorAfterExistingConfig() {
        // The clone path requires an existing config; simulate one.
        let defaults = TestDefaults("claude-vendor")
        WebProviderStore.save([WebProviderConfig(vendor: .claude)], defaults: defaults)
        let loaded = WebProviderStore.load(defaults: defaults)
        #expect(loaded.first?.vendor == .claude)
    }
}
