import Testing
@testable import MyCoderServices

@Suite("Thinking spoiler render inputs")
struct ThinkingSpoilerPresentationTests {
    private let text = "\n  Styled **first**\tline  \nSecond\nThird\nFourth\nFifth 🧭\n"

    @Test("Collapsed reasoning has just the first nonblank line and no Markdown body")
    func collapsedReasoningHidesBody() {
        let presentation = ThinkingSpoilerPresentation(reasoning: text, isExpanded: false, canExpand: true)

        #expect(presentation.headerSuffix == " — Styled **first** line")
        #expect(presentation.markdownText == nil)
    }

    @Test("Expanded reasoning passes the entire original content without a header preview")
    func expandedReasoningKeepsAllLines() {
        let presentation = ThinkingSpoilerPresentation(reasoning: text, isExpanded: true, canExpand: true)

        #expect(presentation.headerSuffix.isEmpty)
        #expect(presentation.markdownText.map { Array($0.utf8) } == Array(text.utf8))
    }

    @Test("An empty body is absent when closed; an expanded loadable body can stay empty",
          arguments: [false, true])
    func absentOrPendingReasoning(canExpand: Bool) {
        let collapsed = ThinkingSpoilerPresentation(reasoning: "", isExpanded: false, canExpand: canExpand)
        let expanded = ThinkingSpoilerPresentation(reasoning: "", isExpanded: true, canExpand: canExpand)

        #expect(collapsed.headerSuffix.isEmpty)
        #expect(collapsed.markdownText == nil)
        #expect(expanded.headerSuffix.isEmpty)
        #expect(expanded.markdownText == (canExpand ? "" : nil))
    }

    @Test("Whitespace-only reasoning does not add a dangling header separator")
    func whitespaceDoesNotBecomePreview() {
        let presentation = ThinkingSpoilerPresentation(reasoning: "\n \t \n", isExpanded: false, canExpand: true)

        #expect(presentation.headerSuffix.isEmpty)
        #expect(presentation.markdownText == nil)
    }
}
