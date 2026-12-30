import Foundation

import MyCoderCore
import MyCoderStorage
/// Read-only context estimate for POST /api/context-preview, using the
/// same presentation format as the local compiled viewer. This preview is not
/// the owner-bound, encoded physical request and never asserts send parity.
package enum ContextPreviewLogic {

    /// Stable names for the API. `String(describing:)` would leak Swift
    /// spelling; these are part of the contract and are tested.
    /// - Input: `status` — SendContextStatus
    /// - Output: String
    /// - What: Stable names for the API. `String(describing:)` would leak Swift spelling; these are part of the contract and are tested.
    /// - Dependencies: `SendContextStatus`
    package static func statusName(_ status: SendContextStatus) -> String {
        switch status {
        case .disabled: return "disabled"
        case .projectless: return "projectless"
        case .noEvidence: return "noEvidence"
        case .compiled: return "compiled"
        case .failed: return "failed"
        case .projectlessFirstTurn: return "projectlessFirstTurn"
        case .chatContext: return "chatContext"
        }
    }

    /// - Input: сообщение, подготовка контекста, стадии, системный промпт.
    /// - Output: словарь для превью контекста.
    /// - What: собирает audit-текст, секции и стадии в payload.
    /// - Dependencies: `SendContextPreparation`, `ContextStageLogLogic.Stage`, `TurnPresentation`, `TurnDelivery`, `ContextPromptLabels`.
    package static func payload(message: String,
                        preparation: SendContextPreparation,
                        stages: [ContextStageLogLogic.Stage],
                        systemPrompt: String,
                        language: AppLanguage = .russian) -> [String: Any] {
        let pack = preparation.pack
        // An existing compiled pack is an exact artifact; never translate its
        // contents. Only this newly generated estimate label follows the locale.
        let requestTitle = ContextPromptLabels.title("Запрос", language: language)
        let auditText = pack?.auditText ?? (systemPrompt.isEmpty ? "" : TurnDelivery.withSystem(
            systemPrompt, modelText: "## \(requestTitle)\n" + message, language: language))
        let tabs = TurnPresentation.sections(auditText).map { section in
            ["title": section.title, "body": section.body]
        }
        var payload: [String: Any] = [
            "message": message,
            "previewKind": "estimate",
            "isPhysicalWire": false,
            "wireNotice": "This read-only context preview is an estimate, not the final encoded model request. "
                + "Exact owner-bound task guidance, history, tool contract and route are resolved for each send.",
            "status": statusName(preparation.status),
            "summary": ContextInterfaceCopy.summary(SendContextPreparationLogic.summary(preparation), language: language),
            "stages": stages.map { ContextStageLogLogic.line(for: $0, language: language) },
            "tabs": tabs,
            "auditText": auditText,
            "modelText": preparation.modelText,
            "modelTextBytes": preparation.modelText.utf8.count,
            "systemPromptBytes": systemPrompt.utf8.count,
            "included": pack?.manifest.included ?? [],
            "dropped": (pack?.manifest.dropped ?? []).map { ["path": $0.path, "reason": $0.reason] },
            "unknowns": pack?.unknowns ?? [],
            "memoryCount": pack?.memoryIDs.count ?? 0,
            "estimatedTokens": pack?.estimatedTokens ?? 0
        ]
        if let warning = preparation.warning {
            payload["warning"] = warning
        }
        return payload
    }
}
