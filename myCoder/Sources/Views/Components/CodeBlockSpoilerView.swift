import AppKit
import SwiftUI

/// Human-readable name for a fence language (`py` → `Python`).
enum CodeLanguageLabel {
    static func name(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "CODE" }
        switch trimmed.lowercased() {
        case "py", "python", "python3": return "Python"
        case "js", "javascript", "jsx", "node": return "JavaScript"
        case "ts", "typescript", "tsx": return "TypeScript"
        case "sh", "bash", "shell", "zsh", "console": return "Bash"
        case "json", "jsonc": return "JSON"
        case "sql", "mysql", "postgresql", "postgres", "sqlite": return "SQL"
        case "html", "htm", "xhtml": return "HTML"
        case "css", "scss", "sass", "less": return "CSS"
        case "swift": return "Swift"
        case "rs", "rust": return "Rust"
        case "go", "golang": return "Go"
        case "kt", "kotlin": return "Kotlin"
        case "md", "markdown": return "Markdown"
        case "yml", "yaml": return "YAML"
        case "diff", "patch": return "Diff"
        default: return trimmed.capitalized
        }
    }
}

/// Fenced code block rendered as a spoiler: language header with a copy
/// button, collapsible body, real syntax colours from the theme chosen in
/// Settings → Code Preview, code font size, line numbers and wrap behaviour.
///
/// The chat previously painted code inside the plain text view, so none of
/// those settings reached it and a Python block looked like highlighted
/// prose. Prose stays in `SelectableMarkdownTextView`; fences become this
/// view (see `MarkdownCodeSegmentLogic`).
struct CodeBlockSpoilerView: View {
    let language: String
    let code: String

    @Environment(\.codeDisplaySettings) private var settings
    @State private var isExpanded: Bool
    @State private var copied = false

    /// Ключ выбора пользователя в `ChatSpoilerStore`: язык + префикс кода
    /// (префикс стабилен при стриминге роста блока). Без store `@State`
    /// терялся при ресайкле строки в LazyVStack — открытый код-блок сам
    /// закрывался при скролле (независимый ревью D2).
    ///
    /// - Input: `language`, `code` — содержимое блока.
    /// - Output: стабильный ID раскрытия.
    /// - What: общий helper, чтобы тестовая фикстура и вью не разъезжались.
    /// - Dependencies: нет.
    static func spoilerID(language: String, code: String) -> String {
        "code-\(language)-\(code.prefix(64).hashValue)"
    }

    private var spoilerKey: String {
        Self.spoilerID(language: language, code: code)
    }

    init(language: String, code: String, startsExpanded: Bool = false) {
        self.language = language
        self.code = code
        let key = Self.spoilerID(language: language, code: code)
        _isExpanded = State(initialValue: ChatSpoilerStore.shared.isExpanded(
            spoilerID: key,
            isActiveDefault: startsExpanded
        ))
    }

    private var palette: CodePalette {
        settings.theme(isLightInterface: Color.mimo.isLightTheme).palette
    }

    private var codeFont: Font {
        .system(size: settings.clampedFontSize, design: .monospaced)
    }

    private var highlighted: AttributedString {
        CodeSyntaxHighlighter.cachedAttributed(code, language: language, palette: palette)
    }

    private var lineCount: Int {
        max(1, code.components(separatedBy: "\n").count)
    }

    /// Свой gutter нужен только когда в коде нет встроенных номеров строк
    /// (`42 | код` от ContextMaterializer). Иначе получался двойной столбец
    /// номеров (C4, жалоба владельца 2026-11-09).
    private var showsGutter: Bool {
        CodeLineNumberingLogic.shouldShowGutter(
            code: code,
            showLineNumbers: settings.showLineNumbers
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isExpanded {
                codeBody
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.background)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(palette.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .animation(SpoilerExpandLogic.animation, value: isExpanded)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button {
                let newValue = !isExpanded
                ChatSpoilerStore.shared.setExpanded(newValue, spoilerID: spoilerKey)
                withAnimation(SpoilerExpandLogic.animation) {
                    isExpanded = newValue
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 10)
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 10))
                    // Закрыт: язык + первая строка кода до конца шапки.
                    Text(CodeLanguageLabel.name(for: language)
                        + SpoilerHeaderPreviewLogic.headerSuffix(
                            isExpanded: isExpanded,
                            preview: SpoilerHeaderPreviewLogic.firstLine(of: code)))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                }
                .foregroundColor(palette.text.opacity(0.8))
                .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())

            Spacer(minLength: 0)

            Text("\(lineCount) \(L.t(AppLocalizationKey.locLines))")
                .font(.system(size: 10))
                .foregroundColor(palette.lineNumber)
                .lineLimit(1)

            Button(action: copyCode) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(copied ? Color.mimo.success : palette.text.opacity(0.7))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(copied ? L.t(AppLocalizationKey.locCopied) : L.t(AppLocalizationKey.locCopy))
            .accessibilityLabel(L.t(AppLocalizationKey.locCopy))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(palette.headerBackground)
    }

    @ViewBuilder
    private var codeBody: some View {
        // Служебные тул-блоки всегда переносим по словам: JSON вызова одной
        // строкой с gutter уезжал за границу панели (owner directive
        // 2026-12-03). Для них gutter не рисуется — номера не совпадут с
        // перенесёнными строками.
        if CodeBlockWrapping.shouldWrap(
            language: language, code: code,
            wrapLongLines: settings.wrapLongLines,
            showLineNumbers: settings.showLineNumbers
        ) {
            codeText
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        } else if showsGutter {
            // Line numbers only line up with logical lines, so a numbered
            // block scrolls horizontally instead of soft-wrapping.
            // The scroll view is pinned to its content height: a chat row can
            // hand it a short height while being re-measured, and a scroll
            // view that accepts that proposal clips (and truncates) the code.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 0) {
                    gutter
                    Rectangle()
                        .fill(palette.border.opacity(0.6))
                        .frame(width: 1)
                    codeText
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.leading, 10)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if settings.wrapLongLines {
            codeText
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                codeText
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(10)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var codeText: some View {
        Text(highlighted)
            .font(codeFont)
            .textSelection(.enabled)
    }

    private var gutter: some View {
        Text((1...lineCount).map(String.init).joined(separator: "\n"))
            .font(codeFont)
            .foregroundColor(palette.lineNumber)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.trailing, 8)
    }

    private func copyCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        withAnimation { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation { copied = false }
        }
    }
}
