import SwiftUI

extension SplitToolInspectorView {

    /// - Input: шаг инспектора.
    /// - Output: аргументы вызова секциями.
    /// - What: маппит argumentSections в «key: value» через пустую строку.
    /// - Dependencies: `ToolCallPresentationLogic`.
    private func argumentsText(for step: ToolCallInspectorStep) -> String {
        ToolCallPresentationLogic.argumentSections(from: step.args)
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n\n")
    }

    /// - Input: иконка, подпись, обработчик.
    /// - Output: кнопка действия инспектора.
    /// - What: Label с иконкой и стилем курсора-руки.
    /// - Dependencies: `HandCursorButtonStyle`.
    private func inspectorAction(
        icon: String,
        title: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .interfaceFont(size: 11, weight: .medium)
                .foregroundColor(Color.mimo.textSecondary)
        }
        .buttonStyle(HandCursorButtonStyle())
    }
}
