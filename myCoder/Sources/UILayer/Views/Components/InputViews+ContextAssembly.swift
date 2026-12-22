import SwiftUI
import AppKit
import Foundation
import MyCoderCore
import MyCoderServices

/// Appearance of the composer and chat journal. Explicit snapshots never use
/// the app globals; the default retains live theme/language lookups.
package struct ContextAssemblyAppearance {
    private let palette: ThemePalette?
    private let language: AppLanguage?

    package init(theme: AppTheme, language: AppLanguage) {
        palette = ThemePalette.palette(for: theme)
        self.language = language
    }

    private init() {
        palette = nil
        language = nil
    }

    fileprivate static var application: Self { Self() }

    /// - Input: a color token of the injected palette.
    /// - Output: the corresponding SwiftUI color.
    /// - What: transforms the same RGB triple used by the application theme.
    /// - Dependencies: none.
    fileprivate func color(_ key: KeyPath<ThemePalette, ThemeRGB>) -> Color {
        let resolved = palette ?? ThemePalette.palette(for: Color.mimo.appThemeNow)
        let (red, green, blue) = resolved[keyPath: key]
        return Color(red: red, green: green, blue: blue)
    }

    /// - Input: a localization key, with optional printf arguments.
    /// - Output: text rendered in the supplied language.
    /// - What: uses the fixed language when supplied and the current language otherwise.
    /// - Dependencies: `LocalizationRuntime.t(_:language:)`.
    fileprivate func text(_ key: AppLocalizationKey, _ arguments: CVarArg...) -> String {
        let language = language ?? LocalizationRuntime.currentLanguage
        let text = LocalizationRuntime.t(key.rawValue, language: language)
        return arguments.isEmpty ? text : String(format: text, arguments: arguments)
    }

    /// - Input: elapsed time of one synthetic or ordinary journal action.
    /// - Output: localized millisecond text.
    /// - What: matches the existing untyped duration translation.
    /// - Dependencies: `LocalizationRuntime.t(_:language:)`.
    fileprivate func duration(_ milliseconds: Int) -> String {
        let language = language ?? LocalizationRuntime.currentLanguage
        return String(format: LocalizationRuntime.t("%d ms", language: language), milliseconds)
    }
}

/// The composer status line, turned into an upward spoiler over the full
/// context-assembly journal (user directive 2026-11-07). One line shows what
/// is happening right now; expanding it lists every action of the run, and
/// every action opens into what was requested, how it was processed and what
/// actually came back.
package struct ContextAssemblyStatusPanel: View {
    package let log: ContextAssemblyLogLogic.Log
    package var isCompiling: Bool = false
    package var currentStage: String = ""
    package var isLoadingMessages: Bool = false
    private let appearance: ContextAssemblyAppearance
    @State private var isExpanded: Bool
    @State private var expandedEntryID: UUID?

    /// `startsExpanded` нужен регрессионному тесту раскладки: раскрытый
    /// журнал не должен увеличивать высоту панели.
    package init(log: ContextAssemblyLogLogic.Log, isCompiling: Bool = false,
                 currentStage: String = "", isLoadingMessages: Bool = false,
                 startsExpanded: Bool = false, appearance: ContextAssemblyAppearance? = nil) {
        self.log = log
        self.isCompiling = isCompiling
        self.currentStage = currentStage
        self.isLoadingMessages = isLoadingMessages
        self.appearance = appearance ?? .application
        _isExpanded = State(initialValue: startsExpanded)
    }

    private var showsJournal: Bool { log.hasEntries || isCompiling }

    /// C7 (2026-12-12): строка состояния всегда занимает одну и ту же
    /// высоту. Раньше она появлялась на время сборки контекста или загрузки
    /// истории и исчезала после — композер менял высоту, лента сдвигалась.
    /// Невидимый шаблон держит место; содержимое рисуется поверх него.
    package var body: some View {
        ZStack(alignment: .topLeading) {
            statusLineTemplate
                .hidden()
                .accessibilityHidden(true)
            statusLine
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Шаблон высоты: самые высокие элементы любой из строк (индикатор
    /// прогресса, иконка, текст 11 pt) с теми же отступами.
    private var statusLineTemplate: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.7)
            Image(systemName: "checkmark.circle.fill")
                .interfaceFont(size: 10)
            Text(verbatim: " ")
                .interfaceFont(size: 11)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var statusLine: some View {
        if showsJournal {
            header
                .background(appearance.color(\.surface).opacity(0.5))
                .overlay(alignment: .top) {
                    Rectangle().fill(appearance.color(\.border).opacity(0.5)).frame(height: 0.5)
                }
                // Журнал — всплывающий слой НАД чатом, а не ещё одна строка
                // в стеке композера (owner report 2026-12-12). Раскрытие не
                // меняет высоту нижней панели, поэтому лента не прыгает.
                // Нижняя кромка карточки прижата к верхней кромке строки
                // состояния. Alignment guide в overlay на живой сборке
                // игнорировался — карточка рисовалась вниз, поверх поля ввода
                // (скриншот владельца 2026-12-12); теперь — `floatingAbove`.
                .floatingAbove(isPresented: isExpanded) {
                    floatingJournal
                        .padding(.horizontal, 8)
                }
        } else if isLoadingMessages {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                Text(appearance.text(.locLoadingMessages))
                    .interfaceFont(size: 11)
                    .foregroundColor(appearance.color(\.textMuted))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                if isCompiling {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                } else {
                    Image(systemName: log.hasProblems ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .interfaceFont(size: 10)
                        .foregroundColor(log.hasProblems ? Color.mimo.warning : Color.mimo.success)
                }
                if isCompiling {
                    Text(headerText)
                        .lineLimit(1)
                        .interfaceFont(size: 11)
                        .foregroundColor(appearance.color(\.textMuted))
                }
                Spacer(minLength: 4)
                Text(appearance.text(.locContextActionsCount, log.entries.count))
                    .interfaceFont(size: 10)
                    .foregroundColor(appearance.color(\.textMuted))
                Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                    .interfaceFont(size: 9, weight: .semibold)
                    .foregroundColor(appearance.color(\.textMuted))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(log.summary.isEmpty ? appearance.text(.locContextAssemblyLog) : log.summary)
    }

    private var headerText: String {
        if isCompiling {
            return currentStage.isEmpty ? appearance.text(.locCompilingPointContext) : currentStage
        }
        if !log.summary.isEmpty { return log.summary }
        return currentStage.isEmpty ? appearance.text(.locCompilingPointContext) : currentStage
    }

    /// Всплывающая карточка журнала над строкой состояния. Живёт в overlay,
    /// поэтому не участвует в раскладке нижней панели.
    private var floatingJournal: some View {
        journal
            .background(appearance.color(\.surface))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(appearance.color(\.border), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
    }

    private var journal: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(log.entries) { entry in
                    ContextAssemblyEntryRow(
                        entry: entry,
                        isExpanded: expandedEntryID == entry.id,
                        appearance: appearance
                    ) {
                        expandedEntryID = expandedEntryID == entry.id ? nil : entry.id
                    }
                }
            }
            .padding(.vertical, 2)
        }
        // В overlay нет высокого proposal от панели: fixedSize заставляет
        // журнал принять высоту содержимого, а frame ограничивает её 260.
        .frame(maxHeight: 260)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One action of the assembly journal. Clicking it opens the three parts the
/// user asked for: what was requested, how it was processed, what came back.
package struct ContextAssemblyEntryRow: View {
    package let entry: ContextAssemblyLogLogic.Entry
    package var isExpanded: Bool = false
    package let onToggle: () -> Void
    private let appearance: ContextAssemblyAppearance

    package init(entry: ContextAssemblyLogLogic.Entry, isExpanded: Bool = false,
                 appearance: ContextAssemblyAppearance? = nil, onToggle: @escaping () -> Void) {
        self.entry = entry
        self.isExpanded = isExpanded
        self.appearance = appearance ?? .application
        self.onToggle = onToggle
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    Image(systemName: statusIcon)
                        .interfaceFont(size: 10)
                        .foregroundColor(statusColor)
                    Text(entry.title)
                        .interfaceFont(size: 11, weight: .medium)
                        .foregroundColor(appearance.color(\.textPrimary))
                    Text(statusLabel)
                        .interfaceFont(size: 10)
                        .foregroundColor(statusColor)
                    Spacer(minLength: 4)
                    if let duration = entry.durationMilliseconds {
                        Text(appearance.duration(duration))
                            .interfaceFont(size: 10)
                            .foregroundColor(appearance.color(\.textMuted))
                    }
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .interfaceFont(size: 8, weight: .semibold)
                        .foregroundColor(appearance.color(\.textMuted))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    detail(appearance.text(.locContextRequestLabel), entry.request)
                    detail(appearance.text(.locContextProcessingLabel), entry.processing)
                    detail(appearance.text(.locContextResultLabel), entry.result.isEmpty ? "—" : entry.result)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
        }
    }

    /// Одна подпись раскрытой записи журнала.
    ///
    /// - Input: заголовок поля и его текст.
    /// - Output: вертикальный блок «подпись + значение».
    /// - What: показывает, что запрошено, как обработано и что вернулось.
    /// - Dependencies: нет.
    private func detail(_ label: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .interfaceFont(size: 10, weight: .semibold)
                .foregroundColor(appearance.color(\.textMuted))
            Text(body)
                .interfaceFont(size: 10, design: .monospaced)
                .foregroundColor(appearance.color(\.textSecondary))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(6)
        .background(appearance.color(\.codeBg).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private var statusLabel: String {
        switch entry.status {
        case .running: return appearance.text(.locContextStatusRunning)
        case .done: return appearance.text(.locContextStatusDone)
        case .warning: return appearance.text(.locContextStatusWarning)
        case .failed: return appearance.text(.locContextStatusFailed)
        case .skipped: return appearance.text(.locContextStatusSkipped)
        }
    }

    private var statusIcon: String {
        switch entry.status {
        case .running: return "circle.dotted"
        case .done: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.octagon.fill"
        case .skipped: return "minus.circle"
        }
    }

    private var statusColor: Color {
        switch entry.status {
        case .running: return appearance.color(\.brand)
        case .done: return Color.mimo.success
        case .warning: return Color.mimo.warning
        case .failed: return Color.mimo.error
        case .skipped: return appearance.color(\.textMuted)
        }
    }
}

/// Карточка, всплывающая НАД видом: её нижняя кромка стоит над верхней
/// кромкой вида, а сама она растёт вверх, поверх ленты чата, не меняя
/// высоту композера.
private struct FloatingAboveModifier<Card: View>: ViewModifier {
    package let isPresented: Bool
    package let gap: CGFloat
    package let card: Card

    /// - Input: вид-хозяин.
    /// - Output: хозяин с карточкой над ним (если показана).
    /// - What: нулевая полоска у верхней кромки хозяина; карточка выровнена
    ///   по её низу и поэтому растёт вверх. Без alignment guide — он в
    ///   overlay терялся, и карточка ложилась вниз, на поле ввода.
    /// - Dependencies: нет.
    package func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            Color.clear
                .frame(height: 0)
                .overlay(alignment: .bottom) {
                    if isPresented {
                        card
                            .offset(y: -gap)
                    }
                }
        }
    }
}

extension View {
    /// Показать карточку над видом, поверх ленты чата.
    ///
    /// - Input: флаг показа, зазор, сама карточка.
    /// - Output: вид с всплывающей карточкой.
    /// - What: журнал сборки и раскрытая цель открываются вверх и не
    ///   меняют высоту композера (C7, C8, F1).
    /// - Dependencies: `FloatingAboveModifier`.
    package func floatingAbove<Card: View>(isPresented: Bool,
                                   gap: CGFloat = 6,
                                   @ViewBuilder card: () -> Card) -> some View {
        modifier(FloatingAboveModifier(isPresented: isPresented, gap: gap, card: card()))
    }
}
