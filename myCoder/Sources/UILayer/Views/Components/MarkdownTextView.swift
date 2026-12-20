import SwiftUI

package struct MarkdownText: View {
    @Environment(\.interfaceFontScale) private var interfaceFontScale
    /// Сервисы окна: выборы пользователя по спойлерам кода.
    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    package let text: String
    package var fontSize: CGFloat = 14
    package var textColor: Color = Color.mimo.textPrimary

    private var scaledFontSize: CGFloat {
        InterfaceTypography.scaled(fontSize, scale: interfaceFontScale)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parseMarkdown().enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let content):
                    Text(content)
                        .font(.system(size: headingSize(level), weight: .bold))
                        .foregroundColor(textColor)
                        .padding(.top, level == 1 ? 4 : 2)

                case .codeBlock(let language, let code):
                    CodeBlockSpoilerView(language: language, code: code, spoilers: environment?.spoilers)

                case .inlineCode(let code):
                    Text(code)
                        .font(.system(size: max(10, scaledFontSize - 1), design: .monospaced))
                        .foregroundColor(Color.mimo.brand)
                        .padding(.horizontal, 4)
                        .background(Color.mimo.brand.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 3))

                case .bold(let content):
                    Text(content)
                        .font(.system(size: scaledFontSize, weight: .bold))
                        .foregroundColor(textColor)

                case .bulletItem(let content):
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .foregroundColor(Color.mimo.textMuted)
                        MarkdownInline(text: content, fontSize: scaledFontSize, textColor: textColor)
                    }

                case .numberedItem(let number, let content):
                    HStack(alignment: .top, spacing: 6) {
                        Text("\(number).")
                            .font(.system(size: scaledFontSize, weight: .medium))
                            .foregroundColor(Color.mimo.thinking)
                            .frame(width: max(16, scaledFontSize + 6), alignment: .trailing)
                        MarkdownInline(text: content, fontSize: scaledFontSize, textColor: textColor)
                    }

                case .blockquote(let content):
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.mimo.brand.opacity(0.4))
                            .frame(width: 3)
                        MarkdownInline(text: content, fontSize: scaledFontSize, textColor: textColor)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    .padding(.leading, 4)

                case .checkbox(let isChecked, let content):
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                            .interfaceFont(size: scaledFontSize)
                            .foregroundColor(isChecked ? Color.mimo.thinking : Color.mimo.textMuted)
                            .frame(width: max(16, scaledFontSize + 4), alignment: .center)
                        MarkdownInline(text: content, fontSize: scaledFontSize, textColor: textColor)
                    }

                case .horizontalRule:
                    Rectangle()
                        .fill(Color.mimo.border)
                        .frame(height: 1)
                        .padding(.vertical, 4)

                case .table(let rows):
                    tableBlock(rows)

                case .paragraph(let content):
                    MarkdownInline(text: content, fontSize: scaledFontSize, textColor: textColor)

                case .math(let latex):
                    Text(LaTeXMathRenderer.render(latex))
                        .font(.system(size: scaledFontSize, design: .monospaced))
                        .foregroundColor(textColor)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 2)
                        .background(Color.mimo.brand.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .textSelection(.enabled)
    }

    /// - Input: уровень заголовка.
    /// - Output: размер шрифта.
    /// - What: +4 для h1, +2 для h2, иначе базовый.
    /// - Dependencies: `scaledFontSize`.
    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return scaledFontSize + 4
        case 2: return scaledFontSize + 2
        default: return scaledFontSize
        }
    }

    /// Whether a code block should be rendered as a unified diff.
    /// Kept on `MarkdownText` because the renderer tests exercise it.
    /// - Input: `code` — String, `language` — String
    /// - Output: Bool
    /// - What: Whether a code block should be rendered as a unified diff. Kept on `MarkdownText` because the renderer tests exercise it.
    /// - Dependencies: `CodeSyntaxHighlighter.isDiff`
    package static func isDiffBlock(_ code: String, language: String) -> Bool {
        CodeSyntaxHighlighter.isDiff(code: code, language: language)
    }

    /// Block kinds of a markdown document. The parsing itself lives in
    /// `MarkdownDocumentParser` so the rich renderer and the single-surface
    /// selectable renderer always agree on the document structure.
    package typealias Block = MarkdownBlock

    /// - Input: нет (читает `text`).
    /// - Output: блоки разметки.
    /// - What: делегирует `MarkdownDocumentParser.parse`.
    /// - Dependencies: `MarkdownDocumentParser`.
    package func parseMarkdown() -> [Block] {
        MarkdownDocumentParser.parse(text)
    }

    @ViewBuilder
    /// - Input: строки таблицы.
    /// - Output: вью таблицы.
    /// - What: считает колонки и рисует заголовок и тело.
    /// - Dependencies: `tableCell`.
    private func tableBlock(_ rows: [[String]]) -> some View {
        if let header = rows.first, rows.count > 1 {
            let columnCount = max(header.count, rows[1...].map(\.count).max() ?? header.count)
            let bodyRows = Array(rows.dropFirst())

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(0..<max(columnCount, 1), id: \.self) { col in
                        tableCell(header, col: col, isHeader: true)
                    }
                }
                .background(Color.mimo.codeHeaderBg)

                ForEach(Array(bodyRows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 0) {
                        ForEach(0..<max(columnCount, 1), id: \.self) { col in
                            tableCell(row, col: col, isHeader: false)
                        }
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.mimo.border.opacity(0.6), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    @ViewBuilder
    /// - Input: строка, колонка, флаг заголовка.
    /// - Output: ячейка таблицы.
    /// - What: берёт значение или пусто и стилизует по заголовку.
    /// - Dependencies: `interfaceFont`.
    private func tableCell(_ row: [String], col: Int, isHeader: Bool) -> some View {
        let value = col < row.count ? row[col] : ""
        HStack(alignment: .top, spacing: 0) {
            if isHeader {
                Text(value)
                    .font(.system(size: scaledFontSize - 1, weight: .semibold))
                    .foregroundColor(textColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
            } else {
                MarkdownInline(text: value, fontSize: scaledFontSize - 1, textColor: textColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
        }
        .background(
            col % 2 == 1 ? Color.mimo.codeBg.opacity(0.5) : Color.clear
        )
        .overlay(
            Rectangle()
                .fill(Color.mimo.border.opacity(0.5))
                .frame(width: col == 0 ? 0 : 1),
            alignment: .leading
        )
    }
}

package struct MarkdownInline: View {
    package let text: String
    package var fontSize: CGFloat = 14
    package var textColor: Color = Color.mimo.textPrimary

    package var body: some View {
        let parts = parseInline(text)
        FlowLayout(parts: parts, fontSize: fontSize, textColor: textColor)
    }

    /// Inline fragment kinds. Parsing lives in `MarkdownInlineParser`.
    package typealias InlinePart = MarkdownInlineToken

    /// - Input: `s`.
    /// - Output: inline-части.
    /// - What: делегирует `MarkdownInlineParser.parse`.
    /// - Dependencies: `MarkdownInlineParser`.
    package func parseInline(_ s: String) -> [InlinePart] {
        MarkdownInlineParser.parse(s)
    }
}

package struct FlowLayout: View {
    package let parts: [MarkdownInline.InlinePart]
    package var fontSize: CGFloat = 14
    package var textColor: Color = Color.mimo.textPrimary

    package var body: some View {
        // macOS 26: склейка `Text + Text` устарела — строка собирается
        // одним AttributedString с атрибутами каждого фрагмента.
        Text(attributedLine)
            .font(.system(size: fontSize))
    }

    /// - Input: `parts`, `fontSize`, `textColor`.
    /// - Output: одна строка со стилями фрагментов.
    /// - What: замена устаревшей склейки `Text + Text` (macOS 26).
    /// - Dependencies: `AttributedString`, `Color.mimo`.
    package var attributedLine: AttributedString {
        var line = AttributedString()
        for part in parts {
            var piece: AttributedString
            switch part {
            case .text(let t):
                piece = AttributedString(t)
                piece.foregroundColor = textColor
            case .bold(let t):
                piece = AttributedString(t)
                piece.inlinePresentationIntent = .stronglyEmphasized
                piece.foregroundColor = textColor
            case .italic(let t):
                piece = AttributedString(t)
                piece.inlinePresentationIntent = .emphasized
                piece.foregroundColor = textColor
            case .code(let t):
                piece = AttributedString(" \(t) ")
                piece.font = Font.system(size: max(10, fontSize - 1), design: .monospaced)
                piece.foregroundColor = Color.mimo.brand
            case .link(let title, let url):
                piece = AttributedString("[\(title)](\(url))")
                piece.underlineStyle = .single
                piece.foregroundColor = Color.mimo.link
            case .mathInline(let latex):
                piece = AttributedString(latex)
                piece.inlinePresentationIntent = .emphasized
                piece.foregroundColor = textColor
            }
            line.append(piece)
        }
        return line
    }
}
