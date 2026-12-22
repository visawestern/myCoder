import Foundation
import Testing
@testable import MyCoderCore

@Suite("Markdown text view refresh does not copy on cache hits")
struct AttributedViewUpdateLogicTests {
    private struct ViewStorage {
        var previous: NSAttributedString?
        var current: NSMutableAttributedString
        var comparisons = 0
        var replacements = 0

        mutating func update(_ render: NSAttributedString) {
            let previous = previous
            let replace = AttributedViewUpdateLogic.needsReplacement(
                render, previous: previous,
                didReceive: { self.previous = $0 },
                contentMatches: {
                    #expect(self.previous === $0)
                    self.comparisons += 1
                    return self.current.isEqual(to: $0)
                }
            )
            if replace {
                current.setAttributedString(render)
                replacements += 1
            }
        }
    }

    @Test("Repeated render identity avoids even a content comparison; equal new identity refreshes once")
    func duplicateObjectAvoidsComparisons() {
        let text = String(repeating: "cached text ", count: 1200)
        let first = NSAttributedString(string: text)
        let sameContent = NSAttributedString(string: text)
        #expect(first !== sameContent)
        var view = ViewStorage(previous: first, current: NSMutableAttributedString(attributedString: first))

        for _ in 0..<30 { view.update(first) }
        #expect(view.comparisons == 0)
        #expect(view.replacements == 0)

        view.update(sameContent)
        #expect(view.previous === sameContent)
        #expect(view.comparisons == 1)
        #expect(view.replacements == 0)
        for _ in 0..<30 { view.update(sameContent) }
        #expect(view.comparisons == 1)
        #expect(view.replacements == 0)
    }

    @Test("A style-only change triggers one storage write and then becomes a cache hit")
    func changedAttributesReplaceContent() {
        let marker = NSAttributedString.Key("fixture-style")
        let before = NSAttributedString(string: "same characters", attributes: [marker: "old"])
        let after = NSAttributedString(string: "same characters", attributes: [marker: "new"])
        var view = ViewStorage(previous: before, current: NSMutableAttributedString(attributedString: before))

        view.update(after)
        view.update(after)
        #expect(view.comparisons == 1)
        #expect(view.replacements == 1)
        #expect(view.current.string == "same characters")
        #expect(view.current.attribute(marker, at: 0, effectiveRange: nil) as? String == "new")
    }
}
