import SwiftUI
import AppKit

import MyCoderCore
import MyCoderStorage
extension MarkdownAttributedStringBuilder {
    /// - Input: `text`; `fontSize`; `textColor`; `projectRoot`; `codeSettings`; `isLightInterface`.
    /// - Output: атрибутированная строка разметки.
    /// - What: парсит markdown на блоки и собирает строку: заголовки, параграфы, списки, код, таблицы, математика.
    /// - Dependencies: `MarkdownDocumentParser`, `InterfacePalette`, `CodeSyntaxHighlighter`, `LaTeXMathRenderer`, `appendInline`, `appendTable`.
    package static func build(
        text: String,
        fontSize: CGFloat,
        textColor: Color,
        projectRoot: String? = nil,
        codeSettings: CodeDisplaySettings = .default,
        isLightInterface: Bool = Color.mimo.isLightTheme
    ) -> NSAttributedString {
        render(
            text: text,
            fontSize: fontSize,
            textColor: textColor,
            projectRoot: projectRoot,
            codeSettings: codeSettings,
            isLightInterface: isLightInterface,
            appTheme: Color.mimo.appThemeNow
        )
    }

    /// - Input: текст и снимок профиля с темой приложения.
    /// - Output: неизменяемая строка с неизменяемыми атрибутами.
    /// - What: строит разметку с той же темой, по которой она кэшируется.
    /// - Dependencies: MarkdownDocumentParser, InterfacePalette.
    static func render(
        text: String,
        fontSize: CGFloat,
        textColor: Color,
        projectRoot: String?,
        codeSettings: CodeDisplaySettings,
        isLightInterface: Bool,
        appTheme: AppTheme
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseColor = NSColor(textColor)
        let interfacePalette = InterfacePalette(isLight: isLightInterface, appTheme: appTheme)
        let muted = interfacePalette.muted
        let brand = interfacePalette.brand
        let codePalette = codeSettings.theme(isLightInterface: isLightInterface).palette
        let codeBackground = NSColor(codePalette.background)
        let codeHeaderBackground = NSColor(codePalette.headerBackground)
        let border = interfacePalette.border

        let baseFont = NSFont.systemFont(ofSize: fontSize)
        let codeFont = NSFont.monospacedSystemFont(ofSize: max(10, fontSize - 1), weight: .regular)
        let captionFont = NSFont.systemFont(ofSize: max(9, fontSize - 4), weight: .semibold)

        let blocks = MarkdownDocumentParser.parse(text)
        for (index, block) in blocks.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "\n"))
            }
            switch block {
            case .heading(let level, let content):
                let size = fontSize + (level == 1 ? 4 : (level == 2 ? 2 : 0))
                let font = NSFont.systemFont(ofSize: size, weight: .bold)
                result.append(NSAttributedString(string: content, attributes: [
                    .font: font,
                    .foregroundColor: baseColor
                ]))

            case .paragraph(let content):
                appendInline(content, to: result, font: baseFont, color: baseColor,
                             codeFont: codeFont, brand: brand, projectRoot: projectRoot)

            case .bulletItem(let content):
                result.append(NSAttributedString(string: "• ", attributes: [
                    .font: baseFont,
                    .foregroundColor: muted
                ]))
                appendInline(content, to: result, font: baseFont, color: baseColor,
                             codeFont: codeFont, brand: brand, projectRoot: projectRoot)

            case .numberedItem(let number, let content):
                result.append(NSAttributedString(string: "\(number). ", attributes: [
                    .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
                    .foregroundColor: interfacePalette.thinking
                ]))
                appendInline(content, to: result, font: baseFont, color: baseColor,
                             codeFont: codeFont, brand: brand, projectRoot: projectRoot)

            case .checkbox(let isChecked, let content):
                result.append(NSAttributedString(string: isChecked ? "☑ " : "☐ ", attributes: [
                    .font: baseFont,
                    .foregroundColor: interfacePalette.thinking
                ]))
                appendInline(content, to: result, font: baseFont, color: baseColor,
                             codeFont: codeFont, brand: brand, projectRoot: projectRoot)

            case .blockquote(let content):
                result.append(NSAttributedString(string: "│ ", attributes: [
                    .font: baseFont,
                    .foregroundColor: brand.withAlphaComponent(0.4)
                ]))
                appendInline(content, to: result, font: baseFont, color: muted,
                             codeFont: codeFont, brand: brand, projectRoot: projectRoot)

            case .inlineCode(let code):
                result.append(NSAttributedString(string: code, attributes: [
                    .font: codeFont,
                    .foregroundColor: brand
                ]))

            case .bold(let content):
                result.append(NSAttributedString(string: content, attributes: [
                    .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                    .foregroundColor: baseColor
                ]))

            case .horizontalRule:
                result.append(NSAttributedString(string: String(repeating: "─", count: 32), attributes: [
                    .font: baseFont,
                    .foregroundColor: border
                ]))

            case .codeBlock(let language, let code):
                let caption = language.isEmpty
                    ? "CODE"
                    : CodeLanguageLabel.name(for: language).uppercased()
                result.append(NSAttributedString(string: caption, attributes: [
                    .font: captionFont,
                    .foregroundColor: NSColor(codePalette.lineNumber),
                    .backgroundColor: codeHeaderBackground
                ]))
                result.append(NSAttributedString(string: "\n"))
                let highlighted = NSMutableAttributedString(attributedString: CodeSyntaxHighlighter.nsAttributed(
                    code,
                    language: language,
                    palette: codePalette,
                    fontSize: codeSettings.clampedFontSize
                ))
                if highlighted.length > 0 {
                    highlighted.addAttribute(
                        .backgroundColor,
                        value: codeBackground,
                        range: NSRange(location: 0, length: highlighted.length)
                    )
                }
                result.append(highlighted)

            case .table(let rows):
                appendTable(rows, to: result, font: codeFont, color: baseColor, muted: muted)

            case .math(let latex):
                result.append(NSAttributedString(string: LaTeXMathRenderer.render(latex), attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: min(fontSize + 1, 18), weight: .regular),
                    .foregroundColor: baseColor
                ]))
            }
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.paragraphSpacing = 6
        paragraph.defaultTabInterval = 18
        // Published renders are shared by the background prewarm and UI.
        // Freeze both mutable objects, not just the attributed-string shell.
        result.addAttributes([.paragraphStyle: paragraph.copy()], range: NSRange(location: 0, length: result.length))
        return NSAttributedString(attributedString: result)
    }

    /// - Input: `content`; `result`; шрифт, цвет, code-шрифт, brand; `projectRoot`.
    /// - Output: нет (дописывает в `result`).
    /// - What: обходит inline-части и добавляет текст, жирный, курсив, код и ссылки.
    /// - Dependencies: `MarkdownInlineParser`, `appendTextWithFilePaths`, `ChatFileOpenLogic`, `ChatFileLinkLogic`, `MarkdownLinkLogic`.
    private static func appendInline(
        _ content: String,
        to result: NSMutableAttributedString,
        font: NSFont,
        color: NSColor,
        codeFont: NSFont,
        brand: NSColor,
        projectRoot: String?
    ) {
        for part in MarkdownInlineParser.parse(content) {
            switch part {
            case .text(let value):
                appendTextWithFilePaths(value, to: result, font: font, color: color, brand: brand, projectRoot: projectRoot)
            case .bold(let value):
                let boldFont = NSFont.systemFont(ofSize: font.pointSize, weight: .bold)
                appendTextWithFilePaths(value, to: result, font: boldFont, color: color, brand: brand, projectRoot: projectRoot)
            case .italic(let value):
                let italic = NSFontManager.shared.convert(
                    NSFont.systemFont(ofSize: font.pointSize),
                    toHaveTrait: .italicFontMask
                )
                appendTextWithFilePaths(value, to: result, font: italic, color: color, brand: brand, projectRoot: projectRoot)
            case .code(let value):
                let codeAttributes: [NSAttributedString.Key: Any] = [
                    .font: codeFont,
                    .foregroundColor: brand,
                    .backgroundColor: brand.withAlphaComponent(0.12)
                ]
                let attributedCode = NSMutableAttributedString(string: value, attributes: codeAttributes)
                if let resolved = ChatFileOpenLogic.resolveFilePath(value, projectRoot: projectRoot) {
                    attributedCode.addAttribute(.chatFilePath, value: resolved, range: NSRange(location: 0, length: attributedCode.length))
                    attributedCode.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: attributedCode.length))
                    // Ссылка своей схемы: без `.link` NSTextView не показывает
                    // курсор-палец и не считает токен кликабельным.
                    if let link = ChatFileLinkLogic.url(forPath: resolved) {
                        attributedCode.addAttribute(.link, value: link, range: NSRange(location: 0, length: attributedCode.length))
                    }
                }
                result.append(attributedCode)
            case .link(let title, let url):
                switch MarkdownLinkLogic.kind(for: url) {
                case .web:
                    result.append(NSAttributedString(string: title, attributes: [
                        .font: font,
                        .foregroundColor: brand,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .link: url
                    ]))
                case .file:
                    // Если title сам является ссылкой схемы `mycoder-file:/путь`,
                    // показываем путь без префикса схемы (иначе пользователь
                    // видел бы сырой адрес «mycoder-file:/…»).
                    let displayTitle = ChatFileLinkLogic.path(fromSchemePrefixedToken: title) ?? title
                    var attributes: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: brand,
                        .underlineStyle: NSUnderlineStyle.single.rawValue
                    ]
                    // Локальный путь: клик открывает меню «Открыть с / Показать
                    // в Finder» (то же поведение, что у путей в тексте).
                    // Если файла нет — остаётся стиль ссылки без клика.
                    if let resolved = MarkdownLinkLogic.resolveFile(url, projectRoot: projectRoot) {
                        attributes[.chatFilePath] = resolved
                        if let link = ChatFileLinkLogic.url(forPath: resolved) {
                            attributes[.link] = link
                        }
                    }
                    result.append(NSAttributedString(string: displayTitle, attributes: attributes))
                case .unsupported:
                    result.append(NSAttributedString(string: title, attributes: [
                        .font: font,
                        .foregroundColor: color
                    ]))
                }
            case .mathInline(let value):
                let italic = NSFontManager.shared.convert(
                    codeFont,
                    toHaveTrait: .italicFontMask
                )
                result.append(NSAttributedString(string: value, attributes: [
                    .font: italic,
                    .foregroundColor: color,
                    .backgroundColor: brand.withAlphaComponent(0.06)
                ]))
            }
        }
    }

    /// Appends plain text while marking any substring that resolves to an
    /// existing file/folder (relative to the project root or absolute) with
    /// `.chatFilePath` so a click opens the "Open with / Reveal in Finder"
    /// menu. Resolved paths are visually underlined in the brand color so the
    /// click target is visible (user request 2026-11-13: "как на ссылку").
    /// - Input: `value`; `result`; шрифт, цвет, brand; `projectRoot`.
    /// - Output: нет (дописывает в `result`).
    /// - What: находит в тексте пути файлов и делает их кликабельными.
    /// - Dependencies: `ChatFileOpenLogic`, `ChatFileLinkLogic`.
    private static func appendTextWithFilePaths(
        _ value: String,
        to result: NSMutableAttributedString,
        font: NSFont,
        color: NSColor,
        brand: NSColor,
        projectRoot: String?
    ) {
        let ns = value as NSString
        guard ns.length > 0 else { return }
        // Potential path tokens are contiguous non-whitespace runs.
        guard let regex = try? NSRegularExpression(pattern: #"\S+"#) else { // best-effort: if the fixed matcher is unavailable, preserve the text as styled prose.
            result.append(NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color]))
            return
        }
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        // Plain words and separators share identical attributes. Emit one
        // contiguous span between links instead of allocating a run per token.
        var last = 0

        /// - Input: UTF-16 end offset of an unresolved plain span.
        /// - Output: none; appends the original span with base attributes.
        /// - What: copies contiguous ordinary text and whitespace unchanged.
        /// - Dependencies: NSString, NSMutableAttributedString.
        func flushPlain(before location: Int) {
            guard location > last else { return }
            result.append(NSAttributedString(
                string: ns.substring(with: NSRange(location: last, length: location - last)),
                attributes: baseAttributes
            ))
        }

        // Обёртки токена («(path)», «"path",») — не часть пути: ядро
        // токена резолвится в файл, обёртки остаются обычным текстом,
        // иначе путь в скобках не становился кликабельным.
        let leadingWrappers: Set<Character> = ["(", "[", "{", "\"", "'", "«", "‘", "“"]
        let trailingPunct: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", ">", "»", "\"", "'"]
        for match in regex.matches(in: value, options: [], range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range)
            var attributes = baseAttributes
            var coreStart = token.startIndex
            while coreStart < token.endIndex, leadingWrappers.contains(token[coreStart]) { coreStart = token.index(after: coreStart) }
            var coreEnd = token.endIndex
            while coreEnd > coreStart, trailingPunct.contains(token[token.index(before: coreEnd)]) { coreEnd = token.index(before: coreEnd) }
            let coreToken = String(token[coreStart..<coreEnd])
            if let resolved = ChatFileOpenLogic.resolveFilePath(coreToken, projectRoot: projectRoot) {
                flushPlain(before: match.range.location)
                attributes[.chatFilePath] = resolved
                attributes[.foregroundColor] = brand
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                // Ссылка своей схемы: без `.link` NSTextView не показывает
                // курсор-палец и не считает токен кликабельным.
                if let link = ChatFileLinkLogic.url(forPath: resolved) {
                    attributes[.link] = link
                }
                if coreStart > token.startIndex {
                    result.append(NSAttributedString(string: String(token[..<coreStart]), attributes: baseAttributes))
                }
                result.append(NSAttributedString(string: coreToken, attributes: attributes))
                if coreEnd < token.endIndex {
                    result.append(NSAttributedString(string: String(token[coreEnd...]), attributes: baseAttributes))
                }
            } else if let schemePath = ChatFileLinkLogic.path(fromSchemePrefixedToken: token),
                      let partition = ChatFileLinkLogic.schemeTokenPartition(token, path: schemePath) {
                flushPlain(before: match.range.location)
                // Модель вернула ссылку своей схемы (`mycoder-file:/путь`):
                // обёртки (кавычки/скобки) остаются обычным текстом, а сам
                // путь рисуется кликабельным и без префикса схемы.
                if !partition.prefix.isEmpty {
                    result.append(NSAttributedString(string: partition.prefix, attributes: baseAttributes))
                }
                var linkAttributes = baseAttributes
                linkAttributes[.chatFilePath] = schemePath
                linkAttributes[.foregroundColor] = brand
                linkAttributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                if let link = ChatFileLinkLogic.url(forPath: schemePath) {
                    linkAttributes[.link] = link
                }
                result.append(NSAttributedString(string: schemePath, attributes: linkAttributes))
                if !partition.suffix.isEmpty {
                    result.append(NSAttributedString(string: partition.suffix, attributes: baseAttributes))
                }
            } else {
                continue // Keep unresolved tokens in the next ordinary span.
            }
            last = NSMaxRange(match.range)
        }
        flushPlain(before: ns.length)
    }

    /// - Input: `rows`; `result`; `font`, `color`, `muted`.
    /// - Output: нет (дописывает в `result`).
    /// - What: рисует markdown-таблицу моноширинным текстом с выравниванием колонок.
    /// - Dependencies: нет.
    private static func appendTable(
        _ rows: [[String]],
        to result: NSMutableAttributedString,
        font: NSFont,
        color: NSColor,
        muted: NSColor
    ) {
        guard !rows.isEmpty else { return }
        let columnCount = max(rows.map(\.count).max() ?? 1, 1)
        var widths = Array(repeating: 0, count: columnCount)
        for row in rows {
            for column in 0..<columnCount {
                let value = column < row.count ? row[column] : ""
                widths[column] = max(widths[column], value.count)
            }
        }

        for (rowIndex, row) in rows.enumerated() {
            var line = ""
            for column in 0..<columnCount {
                let value = column < row.count ? row[column] : ""
                let padded = value.padding(toLength: widths[column], withPad: " ", startingAt: 0)
                line += padded
                if column < columnCount - 1 { line += "  " }
            }
            let isHeader = rowIndex == 0
            result.append(NSAttributedString(string: line, attributes: [
                .font: isHeader ? NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .semibold) : font,
                .foregroundColor: isHeader ? color : muted
            ]))
            if rowIndex < rows.count - 1 {
                result.append(NSAttributedString(string: "\n"))
            }
        }
    }

    /// Height of the laid-out text for a given width.
    /// - Input: `textView`; `width` — ширина раскладки.
    /// - Output: высота текста, минимум 1.
    /// - What: задаёт ширину контейнера и меряет высоту, не трогая кадр вьюхи.
    /// - Dependencies: AppKit (`NSTextView`, layout manager).
    @MainActor
    package static func measuredHeight(for textView: NSTextView, width: CGFloat) -> CGFloat {
        guard width > 0,
              let container = textView.textContainer,
              let layoutManager = textView.layoutManager else { return 0 }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        let containerBoundingRect = layoutManager.usedRect(for: container)
        let insets = textView.textContainerInset
        let height = ceil(containerBoundingRect.height) + insets.height * 2
        // Без setFrameSize: кадр выставит SwiftUI (петля роста bounds, 14.12).
        return max(height, 1)
    }
}
