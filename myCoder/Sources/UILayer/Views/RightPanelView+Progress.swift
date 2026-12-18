import SwiftUI

extension RightPanelView {

    /// - Input: шаг и флаг полного текста.
    /// - Output: строка прогресса с иконкой и заголовком.
    /// - What: цвет/иконка по статусу, зачёркивание завершённых.
    /// - Dependencies: `statusIcon`, `statusColor`.
    private func progressRow(step: TaskStep, fullText: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: statusIcon(step.status))
                .interfaceFont(size: 10, weight: step.status == .inProgress ? .semibold : .regular)
                .foregroundColor(statusColor(step.status))
                .frame(width: 12, alignment: .center)
                .padding(.top, 2)
            
            Text(step.title)
                .interfaceFont(size: 11)
                .foregroundColor(step.status == .completed ? Color.mimo.textMuted : Color.mimo.textPrimary)
                .strikethrough(step.status == .completed)
                .lineLimit(fullText ? nil : 2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .help(step.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(step.title)
    }
    
    /// - Input: статус шага.
    /// - Output: SF Symbol.
    /// - What: switch по StepStatus.
    /// - Dependencies: `RightPanelLayout`.
    private func statusIcon(_ status: StepStatus) -> String {
        switch status {
        case .completed: return "checkmark"
        case .inProgress: return RightPanelLayout.stepInProgressIcon
        case .waiting: return RightPanelLayout.stepWaitingIcon
        }
    }
    
    /// - Input: статус шага.
    /// - Output: цвет индикатора.
    /// - What: switch по StepStatus.
    /// - Dependencies: `Color.mimo`.
    private func statusColor(_ status: StepStatus) -> Color {
        switch status {
        case .completed: return Color.mimo.success
        case .inProgress: return Color.mimo.warning
        case .waiting: return Color.mimo.textMuted
        }
    }
}
