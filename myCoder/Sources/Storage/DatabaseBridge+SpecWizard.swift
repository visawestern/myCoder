import Foundation
import MyCoderCore

extension DatabaseBridge {

    // MARK: - Spec wizard draft

    /// Загружает сохранённый черновик мастера спецификации проекта.
    ///
    /// - Input: projectPath — путь к каталогу проекта.
    /// - Output: SpecWizardDraft? — декодированный черновик или nil.
    /// - What: Находит БД проекта, читает метаданные по ключу spec_wizard_draft и декодирует JSON; при пустом пути, отсутствии значения или ошибке декодирования возвращает nil.
    /// - Dependencies: DatabaseBridge.resolveProjectDatabase, ProjectDatabaseManager, JSONDecoder.
    package func loadSpecWizardDraft(projectPath: String) -> SpecWizardDraft? {
        guard let projectDB = resolveProjectDatabase(for: projectPath),
              let raw = AppLog.attempt("Read spec wizard draft", {
                  try projectDB.metadataValue(forKey: "spec_wizard_draft")
              }) ?? nil,
              !raw.isEmpty, // очищенный черновик хранится пустой строкой — это не ошибка
              let data = raw.data(using: .utf8) else { return nil }
        return AppLog.attempt("Decode spec wizard draft") {
            try JSONDecoder().decode(SpecWizardDraft.self, from: data)
        }
    }

    /// Очищает черновик мастера спецификации проекта.
    ///
    /// - Input: projectPath — путь к каталогу проекта.
    /// - Output: Bool — true, если значение записано; false при отсутствии БД проекта или ошибке записи.
    /// - What: Записывает пустую строку в метаданные spec_wizard_draft; ошибка логируется через print.
    /// - Dependencies: DatabaseBridge.resolveProjectDatabase, ProjectDatabaseManager.
    @discardableResult
    package func clearSpecWizardDraft(projectPath: String) -> Bool {
        guard let projectDB = resolveProjectDatabase(for: projectPath) else { return false }
        do {
            try projectDB.setMetadataValue("", forKey: "spec_wizard_draft")
            return true
        } catch {
           AppLog.append("❌ Failed to clear spec wizard draft: \(error)")
            return false
        }
    }

    /// Сохраняет черновик мастера спецификации в БД проекта.
    ///
    /// - Input: draft — сохраняемый черновик; projectPath — путь к каталогу проекта.
    /// - Output: Bool — true при успешной записи; false при отсутствии БД, ошибке кодирования или записи.
    /// - What: Копирует черновик, проставляет updatedAt текущим временем, кодирует в JSON и пишет в метаданные spec_wizard_draft; ошибка записи логируется.
    /// - Dependencies: DatabaseBridge.resolveProjectDatabase, ProjectDatabaseManager, JSONEncoder.
    @discardableResult
    package func saveSpecWizardDraft(_ draft: SpecWizardDraft, projectPath: String) -> Bool {
        guard let projectDB = resolveProjectDatabase(for: projectPath) else { return false }
        var stored = draft
        stored.updatedAt = Date().timeIntervalSince1970
        guard let data = AppLog.attempt("Encode spec wizard draft", { try JSONEncoder().encode(stored) }),
              let raw = String(data: data, encoding: .utf8) else { return false }
        do {
            try projectDB.setMetadataValue(raw, forKey: "spec_wizard_draft")
            return true
        } catch {
           AppLog.append("❌ Failed to save spec wizard draft: \(error)")
            return false
        }
    }
}
