import Foundation

/// Общие низкоуровневые хелперы разбора параметров действий: типизированные
/// чтения из `[String: Any]` и нормализация значений. Вынесены из основного
/// файла (лимит ≤600 строк).
@MainActor
extension AppActionRouter {
    // MARK: - Parameter helpers

    static func language(named raw: String) -> AppLanguage? {
        if let direct = AppLanguage(rawValue: raw) { return direct }
        switch raw.lowercased() {
        case "en", "english": return .english
        case "ru", "russian": return .russian
        case "es", "spanish": return .spanish
        case "fr", "french": return .french
        case "de", "german": return .german
        case "zh", "chinese": return .chineseSimplified
        case "ja", "japanese": return .japanese
        case "ko", "korean": return .korean
        case "pt", "portuguese": return .portuguese
        case "ar", "arabic": return .arabic
        default: return nil
        }
    }

    func stateName(_ state: SpecWizardChecklistLogic.ItemState) -> String {
        switch state {
        case .done: return "done"
        case .pending: return "pending"
        case .upcoming: return "upcoming"
        }
    }

    func jsonValue(_ raw: String?) -> Any? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    func requireString(_ name: String, _ params: [String: Any]) throws -> String {
        guard let raw = params[name] as? String, !raw.isEmpty else {
            throw AppActionError.missingParameter(name)
        }
        return raw
    }

    func requireBool(_ name: String, _ params: [String: Any]) throws -> Bool {
        guard let value = bool(params[name]) else {
            throw AppActionError.missingParameter(name)
        }
        return value
    }

    func bool(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? Int { return value != 0 }
        if let value = value as? String {
            switch value.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    func int(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? String { return Int(value) }
        if let value = value as? Double { return Int(value) }
        return nil
    }

    // MARK: - Internal models / chat draft rows

    /// - Input: нет.
    /// - Output: строки назначенных внутренних моделей (`providerID/modelID`).
    /// - What: представление стора `InternalModelStore.shared` для ответов API.
    /// - Dependencies: `InternalModelStore`.
    func internalModelRows() -> [[String: Any]] {
        InternalModelStore.shared.models.map {
            ["providerID": $0.providerID, "modelID": $0.modelID]
        }
    }

    /// - Input: `sessionID` — чат.
    /// - Output: словарь черновика: `sessionId`, `text`, `images`, `files`.
    /// - What: читает черновик из БД и декодирует вложения; картинки отдаются
    ///   метаданными (mimeType+bytes), без base64 в ответе.
    /// - Dependencies: `DatabaseManager.getSessionDraft`, `ChatDraftPayload.decode`.
    func draftInfo(sessionID: String) -> [String: Any] {
        let persisted = (try? DatabaseManager.shared.getSessionDraft(sessionId: sessionID))
            ?? (text: nil, attachmentsJSON: nil)
        let decoded = ChatDraftPayload.decode(persisted.attachmentsJSON)
        return [
            "sessionId": sessionID,
            "text": persisted.text ?? "",
            "images": decoded.images.map { image in
                ["mimeType": image.mimeType, "bytes": image.pngData.count] as [String: Any]
            },
            "files": decoded.files.map { file in
                ["name": file.name, "type": file.type.rawValue,
                 "path": file.path ?? NSNull()] as [String: Any]
            }
        ]
    }

    /// - Input: `params` действия `session.draft`; `appState` — для чата по умолчанию.
    /// - Output: словарь черновика после (необязательной) записи текста.
    /// - What: `id` из params или выбранный чат; если пришёл `text` — заменяет
    ///   текст черновика, сохраняя вложения как есть.
    /// - Dependencies: `DatabaseManager.setSessionDraft`, `draftInfo`.
    func sessionDraft(params: [String: Any], appState: AppState) throws -> [String: Any] {
        let sessionID = (params["id"] as? String)
            ?? appState.selectedSession?.id
            ?? ""
        guard !sessionID.isEmpty else { throw AppActionError.missingParameter("id") }
        if let text = params["text"] as? String {
            let current = (try? DatabaseManager.shared.getSessionDraft(sessionId: sessionID))
                ?? (text: nil, attachmentsJSON: nil)
            try DatabaseManager.shared.setSessionDraft(
                sessionId: sessionID,
                text: text.isEmpty ? nil : text,
                attachmentsJSON: current.attachmentsJSON)
        }
        return draftInfo(sessionID: sessionID)
    }
}
