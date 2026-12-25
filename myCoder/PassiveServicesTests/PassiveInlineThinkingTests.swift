import Testing
import MyCoderCore

@Suite("Passive inline reasoning display")
struct PassiveInlineThinkingTests {
    @Test("Ordinary multiline Markdown and Unicode text produce no inline reasoning")
    func ordinaryMarkdown() {
        let examples = [
            "",
            "Short answer",
            "Русский текст, 日本語, ไทย 👩🏽‍💻 e\u{301}",
            "**Bold** and [link](https://example.invalid)\n\nSecond paragraph",
            "\u{FEFF}Plain text\n\n```swift\nlet sample = 3\n```\nEnd",
            "Fullwidth angle 〈think〉 and ＜think＞ in prose",
            String(repeating: "### Paragraph\nA long Unicode answer: café, 🧑‍💻.\n\n", count: 128)
        ]
        for example in examples {
            #expect(!example.utf8.contains(0x3C))
            #expect(ThinkTagLogic.inlineThinking(in: example).isEmpty)
            #expect(ThinkTagLogic.inlineThinking(in: example) ==
                    ThinkTagLogic.extract(from: example).thinking.joined(separator: "\n\n"))
        }
    }

    @Test("Rows containing angle brackets preserve all previous inline extraction")
    func fallbackParity() {
        let examples = [
            "A<think>one</think>B<THINK>two</THINK>C",
            "A<thinK>Unicode case fold</THINK>B",
            "A<THINK >one\nสอง</think  >B",
            "A</think>B<think>C",
            "Check x < 4 and <b>ordinary HTML</b>",
            "A<\u{FE0F}think>modified delimiter</think>B",
            "<think>outside</think>\n```xml\n<think>inside fence</think>\n```\nEnd",
            "```txt\n<think>unclosed fence\n</think>",
            "A<think></think>B",
            "A<think>one<think>nested</think>tail</think>B"
        ]
        for example in examples {
            #expect(example.utf8.contains(0x3C))
            #expect(ThinkTagLogic.inlineThinking(in: example) ==
                    ThinkTagLogic.extract(from: example).thinking.joined(separator: "\n\n"))
        }
        #expect(ThinkTagLogic.inlineThinking(in: examples[0]) == "one\n\ntwo")
        #expect(ThinkTagLogic.inlineThinking(in: examples[4]).isEmpty)
        #expect(ThinkTagLogic.inlineThinking(in: examples[6]) == "outside")
    }
}
