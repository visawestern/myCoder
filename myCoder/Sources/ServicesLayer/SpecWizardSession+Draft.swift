import Foundation
import Combine
import MyCoderCore
import MyCoderStorage

/// Сохранение черновика мастера ТЗ: настройки, чек-лист и история проекта.
extension SpecWizardSession {

    // MARK: - Draft persistence

    /// Writes the small gate draft, the settings row and the five checklist
    /// rows in one pass. Returns false and surfaces the error on the view.
    /// - Input: нет; берёт текущий черновик.
    /// - Output: true, если всё сохранено; иначе текст ошибки в `errorMessage`.
    /// - What: пишет настройки, чек-лист и JSON черновика за один проход.
    /// - Dependencies: `ProjectSpecStore`, `ProjectDatabaseManager.setMetadataValue`, `checklistItems`.
    @discardableResult
    package func saveDraft() -> Bool {
        var storedDraft = draft
        storedDraft.updatedAt = Date().timeIntervalSince1970
        let now = Int64(Date().timeIntervalSince1970)
        let plannerProviderID = draft.plannerProviderID.isEmpty
            ? providerID
            : draft.plannerProviderID
        let coderProviderID = draft.coderProviderID.isEmpty
            ? providerID
            : draft.coderProviderID
        do {
            let existing = try store.settings(projectID: projectID)
            var settings = ProjectSpecSettings(
                projectID: projectID,
                plannerProviderID: plannerProviderID,
                plannerModelID: draft.plannerModel,
                coderProviderID: coderProviderID,
                coderModelID: draft.coderModel,
                status: draft.status.rawValue,
                currentStep: draft.visibleStep.rawValue,
                briefGoal: draft.goal,
                briefStack: draft.stack,
                briefConstraints: draft.constraints,
                createdAt: existing?.createdAt ?? now,
                updatedAt: now,
                completedAt: draft.status == .draft ? nil : (existing?.completedAt ?? now)
            )
            settings.status = draft.status.rawValue
            try store.saveSettings(settings)
            try store.replaceChecklist(projectID: projectID, items: checklistItems(now: now))

            let data = try JSONEncoder().encode(storedDraft)
            guard let raw = String(data: data, encoding: .utf8) else {
                errorMessage = "Could not save the setup draft"
                return false
            }
            try database.setMetadataValue(raw, forKey: "spec_wizard_draft")
            lastSavedAt = Date()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// - Input: время записи.
    /// - Output: пять пунктов чек-листа с состоянием по черновику.
    /// - What: перевод `SpecWizardChecklistLogic.items` в строки базы.
    /// - Dependencies: `SpecWizardChecklistLogic`, `checklistState`.
    private func checklistItems(now: Int64) -> [ProjectSpecChecklistItem] {
        let titles: [SpecWizardChecklistLogic.ItemID: String] = [
            .models: "Planning and coding models",
            .brief: "Project description",
            .interview: "Project questions",
            .specification: "Technical specification",
            .decomposition: "Task breakdown"
        ]
        return SpecWizardChecklistLogic.items(for: draft).enumerated().map { index, item in
            ProjectSpecChecklistItem(
                id: "\(projectID):\(item.id.rawValue)",
                projectID: projectID,
                itemKey: item.id.rawValue,
                title: titles[item.id] ?? item.id.rawValue,
                state: checklistState(item.state),
                detail: nil,
                sortOrder: Int64(index),
                updatedAt: now
            )
        }
    }

    /// - Input: состояние пункта.
    /// - Output: строка состояния для базы.
    /// - What: done, pending или upcoming.
    /// - Dependencies: нет.
    private func checklistState(_ state: SpecWizardChecklistLogic.ItemState) -> String {
        switch state {
        case .done: return "done"
        case .pending: return "pending"
        case .upcoming: return "upcoming"
        }
    }

    /// - Input: действие, тип и id сущности, JSON подробностей.
    /// - Output: нет; сбой записи истории не мешает мастеру.
    /// - What: дописывает запись истории от пользователя.
    /// - Dependencies: `ProjectSpecStore.appendHistory`.
    package func appendHistory(action: String,
                               entityType: String,
                               entityID: String,
                               payloadJSON: String? = nil) {
        let entry = ProjectSpecHistoryEntry(
            id: UUID().uuidString,
            projectID: projectID,
            entityType: entityType,
            entityID: entityID,
            action: action,
            payloadJSON: payloadJSON,
            actor: "user",
            createdAt: Int64(Date().timeIntervalSince1970)
        )
        try? store.appendHistory(entry)
    }
}
