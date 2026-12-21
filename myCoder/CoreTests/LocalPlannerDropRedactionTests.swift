import Foundation
import Testing
@testable import MyCoderCore

@Suite("Planner drop diagnostics mask sensitive model text")
struct LocalPlannerDropRedactionTests {
    @Test func registeredTextIsMaskedBeforeDeliveryWithoutChangingResolution() throws {
        let token = "fixture-private-" + UUID().uuidString.lowercased()
        SecretRedactor.register(token)
        let known = "Sources/Known.swift"
        let safeMiss = "Notes/Черновик.swift"
        let path = "Unseen/\(token).swift"
        let symbol = "symbol_\(token)"
        let input = """
        {"files":["\(known)","\(path)","\(safeMiss)"],"symbols":["\(symbol)"]}
        """
        let plan = try LocalQueryPlanParser.parse(input)
        let context = LocalPlannerContext(
            entities: [.init(kind: .file, path: known, name: "Known")], memoryTags: [])
        var diagnostic: [String] = []
        let result = LocalQueryPlanParser.resolve(plan, context: context) { diagnostic.append($0) }

        #expect(result.plan.files == [known])
        #expect(result.plan.symbols.isEmpty)
        #expect(result.dropped == ["file:\(path)", "file:\(safeMiss)", "symbol:\(symbol)"])
        #expect(diagnostic == [
            "file:Unseen/\(SecretRedactor.mask(token)).swift",
            "file:\(safeMiss)",
            "symbol:symbol_\(SecretRedactor.mask(token))",
        ])
        #expect(!diagnostic.joined().contains(token))
    }
}
