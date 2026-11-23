import SwiftUI
import Testing
@testable import myCoder

/// Рендер `SelectableMarkdownTextView` — AppKit-представителя selectable-стенда
/// — с разными профилями: размер шрифта, явный цвет, светлый/тёмный интерфейс,
/// markdown с кодом и пустой текст.
///
/// Входы: `NSHostingView` и реальный стенд; никаких заглушек.
/// Выходы: исполненные `makeNSView`/`updateNSView` и builder-замыкания в двух
/// темах и двух размерах.
@MainActor
@Suite("Рендер: selectable-стенд markdown", .serialized)
struct SelectableMarkdownRenderTests {

    private let markdown = """
    # Заголовок

    Абзац с **жирным**, *курсивом* и `кодом`.

    ```swift
    let x = 42
    ```

    - пункт один
    - пункт два

    | A | B |
    | --- | --- |
    | 1 | 2 |
    """

    @Test("SelectableMarkdownTextView: богатый markdown")
    func richMarkdown() {
        ViewSmokeHarness.renderStandalone(
            SelectableMarkdownTextView(text: markdown, fontSize: 14))
    }

    @Test("SelectableMarkdownTextView: явный цвет и профиль интерфейса")
    func explicitColorAndProfile() {
        ViewSmokeHarness.renderStandalone(
            SelectableMarkdownTextView(text: "Светлый текст", fontSize: 16,
                                       textColor: Color.mimo.textPrimary,
                                       isLightInterface: true))
        ViewSmokeHarness.renderStandalone(
            SelectableMarkdownTextView(text: "Тёмный текст", fontSize: 12,
                                       textColor: Color.mimo.textSecondary,
                                       isLightInterface: false))
    }

    @Test("SelectableMarkdownTextView: пустой текст и меняющийся")
    func emptyAndChanging() {
        // Пустой текст — отдельная ветка makeNSView.
        ViewSmokeHarness.renderStandalone(
            SelectableMarkdownTextView(text: "", fontSize: 14))

        // updateNSView с новым текстом: рендерим дважды в одном времени.
        for text in ["первый", "второй"] {
            ViewSmokeHarness.renderStandalone(
                SelectableMarkdownTextView(text: text, fontSize: 14,
                                           projectRoot: "/tmp"))
        }
    }
}