import Testing
import Foundation
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

@MainActor
@Suite("Markdown Text Scale & Parsing")
struct MarkdownTextScaleAndParsingTests {

    // MARK: InterfaceTypography.scaled

    @Test("scaled multiplies base by scale and rounds")
    func scaledBasic() {
        #expect(InterfaceTypography.scaled(14, scale: 1.0) == 14)
    }

    @Test("scaled increases size with larger scale")
    func scaledIncrease() {
        #expect(InterfaceTypography.scaled(14, scale: 1.25) == 18) // 17.5 rounded
    }

    @Test("scaled decreases size with smaller scale")
    func scaledDecrease() {
        // 14 * 0.75 = 10.5, rounded(.toNearestOrAwayFromZero) = 11
        #expect(InterfaceTypography.scaled(14, scale: 0.75) == 11)
    }

    @Test("scaled with zero scale returns zero")
    func scaledZero() {
        #expect(InterfaceTypography.scaled(14, scale: 0) == 0)
    }

    @Test("scaled rounds to nearest integer")
    func scaledRounding() {
        // 10 * 0.45 = 4.5 -> 5 (away from zero)
        #expect(InterfaceTypography.scaled(10, scale: 0.45) == 5)
        // 10 * 0.44 = 4.4 -> 4
        #expect(InterfaceTypography.scaled(10, scale: 0.44) == 4)
    }

    // MARK: MarkdownText.parseMarkdown

    @Test("parseMarkdown parses plain text as paragraph")
    func parsePlainText() {
        let view = MarkdownText(text: "Hello world")
        let blocks = view.parseMarkdown()
        #expect(blocks.count == 1)
        if case .paragraph(let content) = blocks[0] {
            #expect(content == "Hello world")
        } else {
            #expect(Bool(false), "Expected .paragraph")
        }
    }

    @Test("parseMarkdown parses heading level 1")
    func parseHeading1() {
        let view = MarkdownText(text: "# Title")
        let blocks = view.parseMarkdown()
        #expect(blocks.count == 1)
        if case .heading(let level, let content) = blocks[0] {
            #expect(level == 1)
            #expect(content == "Title")
        } else {
            #expect(Bool(false), "Expected .heading")
        }
    }

    @Test("parseMarkdown parses heading level 2")
    func parseHeading2() {
        let view = MarkdownText(text: "## Subtitle")
        let blocks = view.parseMarkdown()
        if case .heading(let level, _) = blocks[0] {
            #expect(level == 2)
        }
    }

    @Test("parseMarkdown parses heading level 3")
    func parseHeading3() {
        let view = MarkdownText(text: "### Section")
        let blocks = view.parseMarkdown()
        if case .heading(let level, _) = blocks[0] {
            #expect(level == 3)
        }
    }

    @Test("parseMarkdown parses bullet items")
    func parseBulletItem() {
        let view = MarkdownText(text: "- item one\n- item two")
        let blocks = view.parseMarkdown()
        #expect(blocks.count == 2)
        if case .bulletItem(let content) = blocks[0] {
            #expect(content == "item one")
        } else {
            #expect(Bool(false), "Expected .bulletItem")
        }
    }

    @Test("parseMarkdown parses numbered items")
    func parseNumberedItem() {
        let view = MarkdownText(text: "1. first\n2. second")
        let blocks = view.parseMarkdown()
        #expect(blocks.count == 2)
        if case .numberedItem(let num, let content) = blocks[0] {
            #expect(num == 1)
            #expect(content == "first")
        } else {
            #expect(Bool(false), "Expected .numberedItem")
        }
    }

    @Test("parseMarkdown parses checklist items as checkboxes")
    func parseChecklistItems() {
        let view = MarkdownText(text: "- [x] done\n- [ ] pending")
        let blocks = view.parseMarkdown()
        #expect(blocks.count == 2)
        if case .checkbox(let checked, let content) = blocks[0] {
            #expect(checked)
            #expect(content == "done")
        } else {
            #expect(Bool(false), "Expected .checkbox")
        }
        if case .checkbox(let checked, let content) = blocks[1] {
            #expect(!checked)
            #expect(content == "pending")
        } else {
            #expect(Bool(false), "Expected .checkbox")
        }
    }

    @Test("parseMarkdown treats non-list-dash as checkbox only when bracket present")
    func parsePlainDashIsNotCheckbox() {
        let view = MarkdownText(text: "- just a bullet")
        let blocks = view.parseMarkdown()
        if case .bulletItem = blocks[0] {
            // pass
        } else {
            #expect(Bool(false), "Expected .bulletItem, got \(blocks[0])")
        }
    }

    @Test("parseMarkdown parses code block")
    func parseCodeBlock() {
        let view = MarkdownText(text: "```swift\nlet x = 1\n```")
        let blocks = view.parseMarkdown()
        #expect(blocks.count == 1)
        if case .codeBlock(let lang, let code) = blocks[0] {
            #expect(lang == "swift")
            #expect(code == "let x = 1")
        } else {
            #expect(Bool(false), "Expected .codeBlock")
        }
    }

    @Test("parseMarkdown parses code block without language")
    func parseCodeBlockNoLanguage() {
        let view = MarkdownText(text: "```\nplain code\n```")
        let blocks = view.parseMarkdown()
        #expect(blocks.count == 1)
        if case .codeBlock(let lang, let code) = blocks[0] {
            #expect(lang.isEmpty)
            #expect(code == "plain code")
        }
    }

    @Test("diff block detected from language and from markers")
    func diffBlockDetection() {
        // Explicit diff language
        #expect(MarkdownText.isDiffBlock("+a\n-b\n", language: "diff"))
        #expect(MarkdownText.isDiffBlock("", language: "patch"))
        // Auto-detected from markers with no language
        #expect(MarkdownText.isDiffBlock("@@ -1,3 +1,3 @@\n+hello\n-goodbye\n", language: ""))
        #expect(MarkdownText.isDiffBlock("+++ b/file\n--- a/file\n", language: ""))
        // Plain code is not a diff
        #expect(!MarkdownText.isDiffBlock("let x = 1\nprint(x)\n", language: "swift"))
        #expect(!MarkdownText.isDiffBlock("plain text line\n", language: ""))
    }

    @Test("parseMarkdown parses blockquote")
    func parseBlockquote() {
        let view = MarkdownText(text: "> quoted text")
        let blocks = view.parseMarkdown()
        if case .blockquote(let content) = blocks[0] {
            #expect(content == "quoted text")
        } else {
            #expect(Bool(false), "Expected .blockquote")
        }
    }

    @Test("parseMarkdown parses horizontal rule")
    func parseHorizontalRule() {
        let view = MarkdownText(text: "---")
        let blocks = view.parseMarkdown()
        #expect(blocks.count == 1)
        if case .horizontalRule = blocks[0] {
            // expected
        } else {
            #expect(Bool(false), "Expected .horizontalRule")
        }
    }

    @Test("parseMarkdown parses horizontal rule with asterisks")
    func parseHorizontalRuleAsterisks() {
        let view = MarkdownText(text: "***")
        let blocks = view.parseMarkdown()
        #expect(blocks.count == 1)
        if case .horizontalRule = blocks[0] {
            // expected
        }
    }

    @Test("parseMarkdown сохраняет одиночные переносы строк внутри абзаца")
    func parseParagraphMerge() {
        let view = MarkdownText(text: "line one\nline two")
        let blocks = view.parseMarkdown()
        #expect(blocks.count == 1)
        if case .paragraph(let content) = blocks[0] {
            #expect(content == "line one\nline two")
        }
    }

    @Test("parseMarkdown handles empty string")
    func parseEmptyString() {
        let view = MarkdownText(text: "")
        let blocks = view.parseMarkdown()
        #expect(blocks.isEmpty)
    }

    @Test("parseMarkdown handles string with only whitespace")
    func parseWhitespaceOnly() {
        let view = MarkdownText(text: "   \n  ")
        let blocks = view.parseMarkdown()
        #expect(blocks.isEmpty)
    }
}

// MARK: - PlanQuestionLogic (MSG-14)
