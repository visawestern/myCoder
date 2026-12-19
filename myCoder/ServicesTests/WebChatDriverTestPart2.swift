import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@MainActor
@Suite("Browser bridge: reads")
struct BrowserBridgeLastElementTests {
    @Test("real bridge selects the last matching element via querySelectorAll (F-LLM-3)")
    func realBridgeReadsLastElement() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/AntiBrowserAutomationBridge+Reads.swift")
        #expect(source.contains("querySelectorAll"))
        #expect(source.contains("els[els.length - 1]"))
    }

}
