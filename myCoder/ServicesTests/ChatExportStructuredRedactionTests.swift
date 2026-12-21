import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Export redacts structured tool diagnostics in every rich format")
struct ChatExportStructuredRedactionTests {
    @Test func semanticallyEscapedRegisteredValueIsNeverExported() throws {
        let tail = "fixture-tail-\(UUID().uuidString)"
        let fixture = "diagnostic/\(tail)"
        SecretRedactor.register(fixture)
        // An equivalent representation that is neither the plain value nor
        // the spelling produced by encoding the registered string normally.
        let arguments = #"{"detail":"\u0064iagnostic\/\#(tail)","context":"keep-argument"}"#
        let result = #"{"detail":"\u0064iagnostic\/\#(tail)","context":"keep-result"}"#
        let decoded = try JSONDecoder().decode([String: String].self, from: Data(arguments.utf8))
        #expect(decoded["detail"] == fixture)
        let messages = [
            Message(role: .user, content: "Export this fixture"),
            Message(role: .assistant, content: "Finished", parts: [
                .toolCall(name: "read_file", args: arguments, result: result, callID: "fixture-call"),
            ]),
        ]

        let variants: [ChatExportVariant] = [.copyCalls, .copyResults, .saveMarkdown, .saveHTML, .copyFullJSON, .saveJSON]
        for variant in variants {
            let output = try #require(ChatExportLogic.content(for: variant, messages: messages, title: "Fixture"))
            let containsUnmaskedValue = output.contains(tail)
            let hasMask = output.contains("[masked]")
            let hasArgumentContext = output.contains("keep-argument")
            let hasResultContext = output.contains("keep-result")
            #expect(!containsUnmaskedValue, "Export variant \(variant.rawValue)")
            #expect(hasMask)
            #expect(hasArgumentContext)
            if variant != .copyCalls { #expect(hasResultContext) }
        }
    }
}
