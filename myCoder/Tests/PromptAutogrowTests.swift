import Testing
import Foundation
import AppKit
import SwiftUI
@testable import MyCoderUI
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Prompt Autogrow")
struct PromptAutogrowTests {

    private let fontSize: CGFloat = 14
    private let minHeight: CGFloat = 36
    private let maxHeight: CGFloat = 300

    private func height(_ text: String, width: CGFloat = 400) -> CGFloat {
        PromptAutogrowLogic.height(text: text, width: width, fontSize: fontSize,
                                   minHeight: minHeight, maxHeight: maxHeight)
    }

    @Test("Clamped height grows with content up to max")
    func clampedHeightGrows() {
        let oneLine = PromptAutogrowLogic.clampedHeight(usedHeight: 18, pointSize: 14, minHeight: 36, maxHeight: 90)
        let threeLines = PromptAutogrowLogic.clampedHeight(usedHeight: 54, pointSize: 14, minHeight: 36, maxHeight: 90)
        let tenLines = PromptAutogrowLogic.clampedHeight(usedHeight: 180, pointSize: 14, minHeight: 36, maxHeight: 90)

        #expect(oneLine == 36)
        #expect(threeLines > oneLine)
        #expect(threeLines <= 90)
        #expect(tenLines == 90)
    }

    @Test("Clamped height never falls below min height")
    func clampedHeightRespectsMin() {
        let clamped = PromptAutogrowLogic.clampedHeight(usedHeight: 0, pointSize: 14, minHeight: 36, maxHeight: 90)
        #expect(clamped == 36)
    }

    @Test("Пустое поле — минимальная высота, одна строка тоже")
    func emptyAndOneLineUseMin() {
        #expect(height("") == minHeight)
        #expect(height("привет") == minHeight)
    }

    @Test("Каждая новая строка увеличивает высоту")
    func linesGrowHeight() {
        let one = height("one")
        let two = height("one\ntwo")
        let three = height("one\ntwo\nthree")
        #expect(two > one)
        #expect(three > two)
    }

    @Test("Длинный текст растёт до потолка и не превышает его")
    func longTextClampsToMax() {
        let long = String(repeating: "слово ", count: 400)
        #expect(height(long) == maxHeight)
    }

    @Test("Узкая ширина переносит сильнее широкой")
    func narrowWidthWrapsMore() {
        let text = String(repeating: "слово ", count: 12)
        #expect(height(text, width: 120) > height(text, width: 600))
    }

    @Test("Перевод строки в конце добавляет видимую строку")
    func trailingNewlineAddsLine() {
        let without = height("hello")
        let with = height("hello\n")
        #expect(with > without)
    }

    @Test("Compact prompt mounts an editable AppKit multiline editor")
    func compactFieldIsMultiline() throws {
        let oneLine = "Single-line control"
        let control = mount(ZeroInsetTextField(text: .constant(oneLine), placeholder: "",
                                              multiline: false))
        try #require(descendants(in: control).compactMap { $0 as? NSTextField }
            .contains { $0.isEditable && $0.stringValue == oneLine })
        #expect(multilineEditors(in: control).isEmpty)

        let text = "First line\nSecond line\n"
        let host = mount(CompactChatPromptField(text: .constant(text), placeholder: "Prompt",
                                               onSubmit: {}))
        let editors = multilineEditors(in: host)
        try #require(editors.count == 1)
        let editor = try #require(editors.first)
        #expect(editor.isEditable)
        #expect(editor.isVerticallyResizable)
        #expect(editor.string == text)
    }

    private func mount<V: View>(_ view: V) -> NSHostingView<V> {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 80)
        host.layoutSubtreeIfNeeded()
        _ = host.fittingSize
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func descendants(in root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(in: $0) }
    }

    private func multilineEditors(in host: NSView) -> [NSTextView] {
        descendants(in: host).compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }
    }

    @Test("Compact prompt max height allows growth beyond one line")
    func compactMaxHeightAllowsGrowth() throws {
        let source = try sourceText("myCoder/Sources/UILayer/Views/Components/InputControls.swift")
        #expect(!source.contains("compactSingleLine ? InputLayout.compactTextHeight : InputLayout.textMaxHeight"))
    }

    @Test("Высота поля не задаётся вручную из AppKit-слоя")
    func heightIsNotMutatedByRepresentable() throws {
        let source = try sourceText("myCoder/Sources/UILayer/Views/Components/ZeroInsetTextField.swift")
        // Регрессия: ручная установка frame из updateNSView дралась с layout
        // SwiftUI — поле залипало на двух строках и прокручивалось к каретке.
        #expect(!source.contains("scrollView.frame.size.height = height"))
        #expect(!source.contains("textView.frame.size.height = max("))
        #expect(!source.contains("func sizeThatFits"))
    }

    private func sourceText(_ relativePath: String) throws -> String {
        try RepoRoot.sourceText(relativePath)
    }
}
