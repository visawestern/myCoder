import AppKit
import SwiftUI


/// Fenced code block rendered as a spoiler: language header with a copy
/// button, collapsible body, real syntax colours from the theme chosen in
/// Settings → Code Preview, code font size, line numbers and wrap behaviour.
///
/// The chat previously painted code inside the plain text view, so none of
/// those settings reached it and a Python block looked like highlighted
/// prose. Prose stays in `SelectableMarkdownTextView`; fences become this
/// view (see `MarkdownCodeSegmentLogic`).
package struct CodeBlockSpoilerView: View {
    /// Выборы пользователя по спойлерам окна (книга, п. 3.4); nil — без памяти
    /// (вью вне окна приложения).
    private let spoilers: ChatSpoilerStore?
    private let spoilerID: String?
    package let language: String
    package let code: String

    private let appearance: PassiveRenderAppearance?
    private let captureDisclosureConfiguration: (@MainActor (PrimitiveButtonStyleConfiguration) -> Void)?
    @Environment(\.codeDisplaySettings) private var settings
    @State private var isExpanded: Bool
    @State private var copied = false

    /// - Input: стабильный ID текстовой части сообщения и позиция блока в ней.
    /// - Output: отдельный ключ раскрытия блока на время визита в чат.
    /// - What: одинаковый код в разных местах не делит состояние; дописывание
    ///   текста не меняет позицию существующего блока.
    /// - Dependencies: нет.
    package static func spoilerID(textPartID: String, segmentIndex: Int) -> String {
        "\(textPartID)#code\(segmentIndex)"
    }

    package init(language: String, code: String, startsExpanded: Bool = false,
                 spoilers: ChatSpoilerStore? = nil, spoilerID: String? = nil,
                 appearance: PassiveRenderAppearance? = nil,
                 captureDisclosureConfiguration: (@MainActor (PrimitiveButtonStyleConfiguration) -> Void)? = nil) {
        self.appearance = appearance
        // The alternate disclosure style belongs only to an explicitly
        // configured standalone passive leaf. Ordinary chat views use the
        // unchanged hand-cursor style.
        if case .some = appearance {
            self.captureDisclosureConfiguration = captureDisclosureConfiguration
        } else {
            self.captureDisclosureConfiguration = nil
        }
        self.spoilers = spoilers
        self.spoilerID = spoilerID
        self.language = language
        self.code = code
        let savedValue = spoilerID.flatMap { spoilers?.userValue(for: $0) }
        _isExpanded = State(initialValue: ChatSpoilerStateLogic.isExpanded(
            userValue: savedValue,
            isActiveDefault: startsExpanded
        ))
    }

    private var palette: CodePalette {
        settings.theme(isLightInterface: appearance?.theme.isLight ?? Color.mimo.isLightTheme).palette
    }

    private var codeFont: Font {
        .system(size: settings.clampedFontSize, design: .monospaced)
    }

    private var highlighted: AttributedString {
        // Explicit standalone fixtures render the same attributed value
        // without modifying the process-wide highlight LRU.
        if appearance != nil {
            return CodeSyntaxHighlighter.attributed(code, language: language, palette: palette)
        }
        return CodeSyntaxHighlighter.cachedAttributed(code, language: language, palette: palette)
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

    package var body: some View {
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

    /// - Input: current display choice and optional visit-scoped spoiler identity.
    /// - Output: the inverted display choice.
    /// - What: persist the choice when the leaf has a stable identity.
    /// - Dependencies: ChatSpoilerStore.
    static func toggleDisclosure(current: Bool, store: ChatSpoilerStore?, spoilerID: String?) -> Bool {
        let newValue = !current
        if let spoilerID {
            store?.setExpanded(newValue, spoilerID: spoilerID)
        }
        return newValue
    }

    private var disclosureButton: some View {
        Button {
            let newValue = Self.toggleDisclosure(
                current: isExpanded, store: spoilers, spoilerID: spoilerID
            )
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
    }

    @ViewBuilder
    private var styledDisclosureButton: some View {
        if let captureDisclosureConfiguration {
            disclosureButton.buttonStyle(CapturedDisclosureStyle(capture: captureDisclosureConfiguration))
        } else {
            disclosureButton.buttonStyle(HandCursorButtonStyle())
        }
    }

    /// A standalone passive leaf may capture the real SwiftUI Button
    /// configuration through a public primitive style. Merely mounting it
    /// does not run the action; the fixture may explicitly trigger its own
    /// captured configuration. No system input or accessibility is involved.
    private struct CapturedDisclosureStyle: PrimitiveButtonStyle {
        let capture: @MainActor (Configuration) -> Void

        /// - Input: the real disclosure button configuration.
        /// - Output: its label with a fixture-only mount capture.
        /// - What: expose the public configuration without triggering it.
        /// - Dependencies: SwiftUI PrimitiveButtonStyle.Configuration.
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear { capture(configuration) }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            styledDisclosureButton
                .accessibilityIdentifier("chatCodeBlockDisclosure")

            Spacer(minLength: 0)

            Text("\(lineCount) \(appearance?.text(.locLines) ?? L.t(AppLocalizationKey.locLines))")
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
            .help(copied
                  ? (appearance?.text(.locCopied) ?? L.t(AppLocalizationKey.locCopied))
                  : (appearance?.text(.locCopy) ?? L.t(AppLocalizationKey.locCopy)))
            .accessibilityLabel(appearance?.text(.locCopy) ?? L.t(AppLocalizationKey.locCopy))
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

    /// One label per logical line, independent of the viewport width.
    var gutterLabels: String {
        (1...lineCount).map(String.init).joined(separator: "\n")
    }

    private var gutter: some View {
        Text(gutterLabels)
            .font(codeFont)
            .foregroundColor(palette.lineNumber)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.trailing, 8)
            .accessibilityIdentifier("chatCodeLineNumberGutter")
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: копирует код в pasteboard и на 1.5 с показывает «скопировано».
    /// - Dependencies: `NSPasteboard.general`, `code`, `copied`.
    private func copyCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        withAnimation { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation { copied = false }
        }
    }
}
