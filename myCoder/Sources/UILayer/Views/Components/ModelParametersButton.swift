import SwiftUI
import AppKit

extension AppState {
    /// - Input: the exact token shared by the warning card and model button in its ContentView.
    /// - Output: a scope for the currently selected chat and parameter model.
    /// - What: derives the delivery target from live state, never from current native focus.
    /// - Dependencies: ModelSelectionPresentationLogic, ModelParametersOpenScope.
    @MainActor
    func modelParametersOpenScope(windowID: UUID?) -> ModelParametersOpenScope? {
        let modelID = ModelSelectionPresentationLogic.parameterModelID(
            selectedModel: selectedModel, effectiveModel: effectiveSelectedModel()
        )
        return ModelParametersOpenScope(
            windowID: windowID, sessionID: selectedSessionID,
            selectionEpoch: sessionRecords.selectionEpoch, modelID: modelID
        )
    }
}

/// Gear button opening a popover to edit per-model call parameters
/// (plan Раздел 13 п.14) — the model menu previously opened nothing.
package struct ModelParametersButton: View {
    @EnvironmentObject package var appState: AppState
    @Environment(\.chatExportWindowID) private var chatExportWindowID
    @State private var isOpen = false
    @State private var params = ModelCallParameters()
    @State private var temperatureText = ""
    @State private var maxTokensText = ""
    @State private var topPText = ""
    @State private var systemText = ""
    @State private var requestLimitText = ""
    @State private var tokenQuotaText = ""
    @State private var validationMessage: String?

    package var body: some View {
        Button(action: {
            load()
            isOpen.toggle()
        }) {
            Image(systemName: params.isCustomized ? "slider.horizontal.3" : "slider.horizontal.below.rectangle")
                .interfaceFont(size: 11)
                .foregroundColor(params.isCustomized ? Color.mimo.brand : Color.mimo.textMuted)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t(AppLocalizationKey.locModelParameters))
        .onReceive(NotificationCenter.default.publisher(for: .openModelParameters)) { notice in
            guard appState.modelParametersOpenScope(windowID: chatExportWindowID)?.matches(notice) == true else { return }
            load()
            isOpen = true
        }
        .popover(isPresented: $isOpen) {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(L.t(AppLocalizationKey.locParametersFor)) — \(ModelSelectionPresentationLogic.displayModel(selectedModel: appState.selectedModel, effectiveModel: appState.effectiveSelectedModel()) ?? L.t(AppLocalizationKey.locModelPlaceholder))")
                    .interfaceFont(size: 12, weight: .semibold)
                    .foregroundColor(Color.mimo.textPrimary)
                field(L.t("Temperature (0–2)"), text: $temperatureText, placeholder: L.t(AppLocalizationKey.locDefault))
                field(L.t("Max tokens"), text: $maxTokensText, placeholder: L.t(AppLocalizationKey.locDefault))
                field(L.t("Top P (0–1)"), text: $topPText, placeholder: L.t(AppLocalizationKey.locDefault))
                field(L.t("Request limit per minute (0 = unlimited)"), text: $requestLimitText, placeholder: "0")
                field(L.t("Token quota per minute (0 = unlimited)"), text: $tokenQuotaText, placeholder: "0")
                Text(L.t(AppLocalizationKey.locSystemPrompt)).interfaceFont(size: 11).foregroundColor(Color.mimo.textMuted)
                TextEditor(text: $systemText)
                    .frame(height: 60).font(.system(size: 12))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.mimo.border, lineWidth: 1))
                if let validationMessage {
                    Text(validationMessage)
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button(L.t(AppLocalizationKey.locResetButton)) { resetAll() }
                        .buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.error).interfaceFont(size: 11)
                    Spacer()
                    Button(L.t(AppLocalizationKey.locSave)) {
                        guard save() else { return }
                        isOpen = false
                    }
                        .buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.brand).interfaceFont(size: 12, weight: .medium)
                }
            }
            .padding(14).frame(width: 280)
        }
    }

    /// - Input: подпись, биндинг, плейсхолдер.
    /// - Output: поле с подписью.
    /// - What: рисует label и TextField в стиле zcode.
    /// - Dependencies: `zcodeTextFieldStyle`, `interfaceFont`.
    private func field(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).interfaceFont(size: 11).foregroundColor(Color.mimo.textMuted)
            TextField(placeholder, text: text).zcodeTextFieldStyle().interfaceFont(size: 12)
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: достаёт сохранённые параметры модели и раскладывает в текстовые поля.
    /// - Dependencies: `ModelCallParametersStore`, `ModelSelectionPresentationLogic`.
    private func load() {
        validationMessage = nil
        params = ModelCallParametersStore.parameters(for: ModelSelectionPresentationLogic.parameterModelID(selectedModel: appState.selectedModel, effectiveModel: appState.effectiveSelectedModel()) ?? "")
        temperatureText = params.temperature.map { String($0) } ?? ""
        maxTokensText = params.maxTokens.map { String($0) } ?? ""
        topPText = params.topP.map { String($0) } ?? ""
        requestLimitText = params.requestLimitPerMinute.map { String($0) } ?? ""
        tokenQuotaText = params.tokenQuotaPerMinute.map { String($0) } ?? ""
        systemText = params.systemPrompt ?? ""
    }

    @discardableResult
    /// - Input: нет.
    /// - Output: true, если параметры валидны и сохранены.
    /// - What: валидирует текстовые поля и пишет их в store.
    /// - Dependencies: `ModelCallParametersValidationLogic.parse`, `ModelCallParametersStore`.
    private func save() -> Bool {
        guard let p = ModelCallParametersValidationLogic.parse(
            temperature: temperatureText,
            maxTokens: maxTokensText,
            topP: topPText,
            systemPrompt: systemText,
            requestLimit: requestLimitText,
            tokenQuota: tokenQuotaText
        ) else {
            validationMessage = "Invalid values. Temperature must be 0–2, Top P must be 0–1, Max tokens a positive integer, and quota limits non-negative integers."
            return false
        }
        guard let modelID = ModelSelectionPresentationLogic.parameterModelID(selectedModel: appState.selectedModel, effectiveModel: appState.effectiveSelectedModel()) else {
            validationMessage = "No model is selected."
            return false
        }
        ModelCallParametersStore.set(p, for: modelID)
        params = p
        validationMessage = nil
        return true
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает поля и сбрасывает сохранённые параметры модели.
    /// - Dependencies: `ModelSelectionPresentationLogic`, `ModelCallParametersStore`.
    private func resetAll() {
        temperatureText = ""
        maxTokensText = ""
        topPText = ""
        systemText = ""
        requestLimitText = ""
        tokenQuotaText = ""
        validationMessage = nil
        guard let modelID = ModelSelectionPresentationLogic.parameterModelID(selectedModel: appState.selectedModel, effectiveModel: appState.effectiveSelectedModel()) else { return }
        ModelCallParametersStore.set(ModelCallParameters(), for: modelID)
        params = ModelCallParameters()
    }
}
