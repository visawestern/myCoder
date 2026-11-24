import Foundation
import Testing
@testable import myCoder

/// Непокрытые ветви чистых хелперов: BrowserFetchRendering.stringifyJSResult,
/// ProviderSettingsLogic.migrateLegacyThinkingLevel/variantLabel.
@Suite("Разные чистые хелперы — граничные ветви")
struct MiscPureLogicEdgeTests {

    @Test("stringifyJSResult: nil/строка/JSON/число")
    func stringifyJSResult() {
        #expect(BrowserFetchRendering.stringifyJSResult(nil) == "null")
        #expect(BrowserFetchRendering.stringifyJSResult("plain") == "plain")
        let json = BrowserFetchRendering.stringifyJSResult(["b": 2, "a": 1])
        #expect(json.contains("\"a\""))
        #expect(BrowserFetchRendering.stringifyJSResult(42) == "42")
    }

    @Test("migrateLegacyThinkingLevel: все legacy-значения")
    func migrateThinkingLevel() {
        #expect(ProviderSettingsLogic.migrateLegacyThinkingLevel(ThinkingLevel.noThinking.rawValue) == "low")
        #expect(ProviderSettingsLogic.migrateLegacyThinkingLevel(ThinkingLevel.high.rawValue) == "medium")
        #expect(ProviderSettingsLogic.migrateLegacyThinkingLevel(ThinkingLevel.max.rawValue) == "high")
        #expect(ProviderSettingsLogic.migrateLegacyThinkingLevel("custom") == "custom")
        #expect(ProviderSettingsLogic.migrateLegacyThinkingLevel("") == nil)
    }

    @Test("variantLabel: capitalizing")
    func variantLabel() {
        #expect(ProviderSettingsLogic.variantLabel("fast") == "Fast")
    }
}
