import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви чистых хелперов: BrowserFetchRendering.stringifyJSResult,
/// ProviderSettingsLogic.variantLabel.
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

    @Test("variantLabel: capitalizing")
    func variantLabel() {
        #expect(ProviderSettingsLogic.variantLabel("fast") == "Fast")
    }
}
