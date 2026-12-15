import SwiftUI
import Foundation

/// Shows the FULL prompt of a goal — the goal, its plan, the continuation
/// instruction and the devil's-advocate verification prompt (user directive
/// 2026-11-08). The prompt is taller than the visible window by design, so
/// it scrolls inside its own frame instead of pushing the panel away.
///
/// `GoalPromptPresentation.visibleLineLimit` (10) is the height cue: when
/// the prompt is shorter the scroll area collapses to its natural size.
package struct GoalPromptView: View {
    package let text: String
    package let language: AppLanguage
    /// Корень проекта для разрешения путей в тексте: совпавшие с диском
    /// пути рендерятся ссылками и открывают меню действий (owner report
    /// 2026-12-07), а не голым текстом.
    package var projectRoot: String? = nil

    private var presentation: GoalPromptPresentation {
        GoalPromptPresentation(text: text)
    }

    /// Тот же selectable-рендер, что у чата: пути кликабельны с меню,
    /// подчёркивания в путях не съедаются курсивом.
    private var promptText: some View {
        SelectableMarkdownTextView(
            text: text, fontSize: 10,
            textColor: Color.mimo.textSecondary, projectRoot: projectRoot)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "doc.text.magnifyingglass")
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
                Text(L.t(AppLocalizationKey.locGoalFullPrompt))
                    .interfaceFont(size: 10, weight: .medium)
                    .foregroundColor(Color.mimo.textSecondary)
            }
            if presentation.exceedsVisibleLines {
                ScrollView {
                    promptText
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: scrollHeight)
            } else {
                promptText
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// Ten wrapped lines at the panel's type size.
    private var scrollHeight: CGFloat {
        CGFloat(GoalPromptPresentation.visibleLineLimit) * 16
    }
}
