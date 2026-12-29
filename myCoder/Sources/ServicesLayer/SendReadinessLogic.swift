import Foundation

import MyCoderCore
import MyCoderStorage
package enum SendReadinessLogic {
    /// Проверяет, требуется ли подключение к MiMo Serve или готовность прямого provider route.
    /// Если выбран кастомный провайдер с API-ключом — сервер не обязателен.
    /// - Input: `serverConnected` — Bool, `selectedProviderID` — String, `customProviders` — [CustomProvider], `localProviderIDs` — [String], `webProviderIDs` — [String], `serverProviderIDs` — [String], `webConnected` — Bool?
    /// - Output: String?
    /// - What: Проверяет, требуется ли подключение к MiMo Serve или готовность прямого provider route. Если выбран кастомный провайдер с API-ключом — сервер не обязателен.
    /// - Dependencies: `CustomProvider`, `SendProviderReadinessLogic.connectionValidationError`, `SendProviderReadinessLogic`, `CustomProviderState`
    package static func connectionValidationError(
        serverConnected: Bool,
        selectedProviderID: String = "",
        customProviders: [CustomProvider] = [],
        localProviderIDs: [String] = [],
        webProviderIDs: [String] = [],
        serverProviderIDs: [String] = [],
        webConnected: Bool? = nil
    ) -> String? {
        if customProviders.contains(where: { $0.id == selectedProviderID && !$0.type.supportsDirectAPI }) {
            return "This saved provider is no longer supported. Select an API provider before sending."
        }
        return SendProviderReadinessLogic.connectionValidationError(
            serverConnected: serverConnected,
            selectedProviderID: selectedProviderID,
            customProviders: customProviders.map {
                SendProviderReadinessLogic.CustomProviderState(
                    id: $0.id,
                    isEnabled: $0.isEnabled,
                    requiresAPIKey: $0.requiresAPIKey,
                    hasAPIKey: !$0.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            },
            localProviderIDs: localProviderIDs,
            webProviderIDs: webProviderIDs,
            serverProviderIDs: serverProviderIDs,
            webConnected: webConnected
        )
    }

    /// - Input: id модели и провайдера, фактическая модель.
    /// - Output: текст ошибки или nil, если отправлять можно.
    /// - What: проверяет валидность модели и провайдера.
    /// - Dependencies: `SendProviderReadinessLogic`.
    package static func sendValidationError(
        modelID: String,
        providerID: String?,
        effectiveModelID: String? = nil
    ) -> String? {
        let trimmedModel = SendProviderReadinessLogic.modelValidationID(
            selectedModel: modelID,
            effectiveModel: effectiveModelID ?? ""
        )
        guard !trimmedModel.isEmpty else {
            return "Select a model before sending."
        }
        guard let providerID,
              !providerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Select a provider for this model."
        }
        return nil
    }

    /// - Input: текст, картинки, файлы, id модели и провайдера.
    /// - Output: true, если можно отправлять.
    /// - What: требует контент и валидную модель/провайдера.
    /// - Dependencies: `ClipboardImage`, `FileInfo`, `sendValidationError`.
    package static func canSendMessage(
        text: String,
        images: [ClipboardImage],
        files: [FileInfo],
        modelID: String,
        providerID: String?,
        serverConnected: Bool = false,
        customProviders: [CustomProvider] = [],
        localProviderIDs: [String] = [],
        webProviderIDs: [String] = [],
        serverProviderIDs: [String] = [],
        webConnected: Bool? = nil
    ) -> Bool {
        if BuiltInSlashCommand.isLocalInput(text) { return true }
        return MessageSendValidation.canSend(text: text, images: images, files: files)
            && sendValidationError(modelID: modelID, providerID: providerID) == nil
            && connectionValidationError(
                serverConnected: serverConnected,
                selectedProviderID: providerID ?? "",
                    customProviders: customProviders,
                localProviderIDs: localProviderIDs,
                webProviderIDs: webProviderIDs,
                serverProviderIDs: serverProviderIDs,
                webConnected: webConnected
            ) == nil
    }
}

/// Human-readable reason a send is blocked, for showing the user WHY the send
/// button is disabled (Round 8 P1 — the old UI disabled the button silently).
package enum SendReadinessReason {
    /// Returns the FIRST blocking condition as an actionable message, or nil
    /// when the send is ready. The UI surfaces this instead of a silent no-op.
    /// - Input: `text` — String, `images` — [ClipboardImage], `files` — [FileInfo], `modelID` — String, `providerID` — String?, `serverConnected` — Bool, `customProviders` — [CustomProvider], `localProviderIDs` — [String], `webProviderIDs` — [String], `serverProviderIDs` — [String], `webConnected` — Bool?
    /// - Output: нет
    /// - What: Returns the FIRST blocking condition as an actionable message, or nil when the send is ready. The UI surfaces this instead of a silent no-op.
    /// - Dependencies: `ClipboardImage`, `FileInfo`, `CustomProvider`, `MessageSendValidation.canSend`, `Type`, `SendReadinessLogic.sendValidationError`
    package static func reason(
        text: String,
        images: [ClipboardImage],
        files: [FileInfo],
        modelID: String,
        providerID: String?,
        serverConnected: Bool,
        customProviders: [CustomProvider],
        localProviderIDs: [String],
        webProviderIDs: [String] = [],
        serverProviderIDs: [String] = [],
        webConnected: Bool? = nil,
        effectiveModelID: String? = nil
    ) -> String? {
        if BuiltInSlashCommand.isLocalInput(text) { return nil }
        // Empty input blocks send with an actionable message (Round 8 P1: the
        // disabled button must explain WHY). Visibility is gated by the UI
        // (InputViews.displayedReason), not by hiding the reason here.
        if !MessageSendValidation.canSend(text: text, images: images, files: files) {
            return "Type a message or attach a file to send."
        }
        if let error = SendReadinessLogic.sendValidationError(
            modelID: modelID,
            providerID: providerID,
            effectiveModelID: effectiveModelID
        ) {
            return error
        }
        return SendReadinessLogic.connectionValidationError(
            serverConnected: serverConnected,
            selectedProviderID: providerID ?? "",
            customProviders: customProviders,
            localProviderIDs: localProviderIDs,
            webProviderIDs: webProviderIDs,
            serverProviderIDs: serverProviderIDs,
            webConnected: webConnected
        )
    }
}
