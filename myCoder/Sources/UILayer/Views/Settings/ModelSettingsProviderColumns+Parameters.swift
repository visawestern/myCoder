import SwiftUI

extension ModelSettingsProviderColumns {

    @ViewBuilder
    package var modelParametersPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.t(AppLocalizationKey.locModelParameters))
                        .interfaceFont(size: 14, weight: .semibold)
                        .foregroundColor(Color.mimo.textPrimary)
                    Text("\(parameterProviderID.isEmpty ? L.t(AppLocalizationKey.locProvider) : parameterProviderID) / \(parameterModelID)")
                        .interfaceFont(size: 10, design: .monospaced)
                        .foregroundColor(Color.mimo.textMuted)
                }
                Spacer()
                Button {
                    parameterModelID = ""
                    parameterError = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .interfaceFont(size: 15)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t(AppLocalizationKey.locCloseModelParameters))
                .accessibilityLabel(L.t(AppLocalizationKey.locCloseModelParameters))
            }


            ModelMetadataEditor(
                modelID: parameterModelID,
                providerID: parameterProviderID,
                serverModel: ProviderSettingsLogic.model(
                    for: parameterModelID,
                    in: appState.serverProviders,
                    providerID: parameterProviderID.isEmpty ? nil : parameterProviderID
                )
            )

            HStack(spacing: 10) {
                InlineEditableField(
                    title: L.t(AppLocalizationKey.locTemperature),
                    value: parameterTemperature,
                    placeholder: L.t(AppLocalizationKey.locDefault),
                    monospaced: true
                ) { value in
                    parameterTemperature = value
                    saveParameters()
                }
                InlineEditableField(
                    title: L.t(AppLocalizationKey.locMaxTokens),
                    value: parameterMaxTokens,
                    placeholder: L.t(AppLocalizationKey.locDefault),
                    monospaced: true
                ) { value in
                    parameterMaxTokens = value
                    saveParameters()
                }
                InlineEditableField(
                    title: L.t(AppLocalizationKey.locTopP),
                    value: parameterTopP,
                    placeholder: L.t(AppLocalizationKey.locDefault),
                    monospaced: true
                ) { value in
                    parameterTopP = value
                    saveParameters()
                }
            }

            InlineEditableTextArea(
                title: L.t(AppLocalizationKey.locSystemPromptOverride),
                value: parameterSystemPrompt,
                placeholder: L.t(AppLocalizationKey.locDefault)
            ) { value in
                parameterSystemPrompt = value
                saveParameters()
            }

            if let parameterError {
                Text(parameterError)
                    .interfaceFont(size: 10, weight: .medium)
                    .foregroundColor(Color.mimo.error)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text(L.t(AppLocalizationKey.locBlankValuesProviderDefaults))
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
                Spacer()
                Button(L.t(AppLocalizationKey.locResetParameters)) { resetParameters() }
                    .buttonStyle(HandCursorButtonStyle())
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textSecondary)
                    .help(L.t(AppLocalizationKey.locResetParameters))
            }
        }
        .padding(14)
        .background(Color.mimo.surface)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.mimo.brand.opacity(0.35), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .transition(.move(edge: .top).combined(with: .opacity))
    }


    /// - Input: id модели и провайдера.
    /// - Output: нет.
    /// - What: запоминает цель и заполняет поля сохранёнными параметрами.
    /// - Dependencies: `ModelCallParametersStore`.
    package func openParameters(modelID: String, providerID: String) {
        parameterModelID = modelID
        parameterProviderID = providerID
        let params = ModelCallParametersStore.parameters(for: modelID)
        parameterTemperature = params.temperature.map { String($0) } ?? ""
        parameterMaxTokens = params.maxTokens.map { String($0) } ?? ""
        parameterTopP = params.topP.map { String($0) } ?? ""
        parameterSystemPrompt = params.systemPrompt ?? ""
        parameterError = nil
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает все поля параметров.
    /// - Dependencies: поля состояния.
    package func resetParameters() {
        parameterTemperature = ""
        parameterMaxTokens = ""
        parameterTopP = ""
        parameterSystemPrompt = ""
        saveParameters()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: валидирует поля и сохраняет параметры для выбранной модели или показывает ошибку.
    /// - Dependencies: `ModelCallParametersValidationLogic`, `ModelCallParametersStore`.
    package func saveParameters() {
        guard !parameterModelID.isEmpty else { return }
        let trimmedTemperature = parameterTemperature.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMaxTokens = parameterMaxTokens.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTopP = parameterTopP.trimmingCharacters(in: .whitespacesAndNewlines)
        let temperature = trimmedTemperature.isEmpty ? nil : Double(trimmedTemperature)
        let maxTokens = trimmedMaxTokens.isEmpty ? nil : Int(trimmedMaxTokens)
        let topP = trimmedTopP.isEmpty ? nil : Double(trimmedTopP)
        guard trimmedTemperature.isEmpty || temperature != nil,
              trimmedMaxTokens.isEmpty || maxTokens != nil,
              trimmedTopP.isEmpty || topP != nil else {
            parameterError = L.t(AppLocalizationKey.locUseNumericParameters)
            return
        }
        if let temperature, !(0...2).contains(temperature) {
            parameterError = L.t(AppLocalizationKey.locTemperatureRange)
            return
        }
        if let maxTokens, maxTokens <= 0 {
            parameterError = L.t(AppLocalizationKey.locMaxTokensRange)
            return
        }
        if let topP, !(0...1).contains(topP) {
            parameterError = L.t(AppLocalizationKey.locTopPRange)
            return
        }
        ModelCallParametersStore.set(
            ModelCallParameters(
                temperature: temperature,
                maxTokens: maxTokens,
                topP: topP,
                systemPrompt: {
                    let trimmed = parameterSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }()
            ),
            for: parameterModelID
        )
        parameterError = nil
    }

    /// Разделить modelID на префикс (провайдер) и имя модели
    /// Например "oc/deepseek" → ("oc", "deepseek"), "gpt-4" → (nil, "gpt-4")
    /// - Input: `modelID` — String
    /// - Output: (prefix: String?, name: String)
    /// - What: Разделить modelID на префикс (провайдер) и имя модели Например "oc/deepseek" → ("oc", "deepseek"), "gpt-4" → (nil, "gpt-4")
    /// - Dependencies: `ModelGroupingLogic.splitModelID`
    package static func splitModelID(_ modelID: String) -> (prefix: String?, name: String) {
        ModelGroupingLogic.splitModelID(modelID)
    }
}
