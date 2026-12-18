import Foundation

/// Модели системы полноценного отката диалога (rollback). Все типы —
/// чистые value-типы, без зависимости от UI и хранилищ, чтобы планирование
/// и отчётность были тестируемы без I/O.

import MyCoderCore
import MyCoderStorage
/// Минимальное представление сообщения чата для планирования отката.
package struct RollbackMessageRef: Equatable, Sendable, Codable {
    package let id: String
    package let createdAt: Double
    package let role: String
    package let content: String

    package init(id: String, createdAt: Double, role: String, content: String) {
        self.id = id
        self.createdAt = createdAt
        self.role = role
        self.content = content
    }
}

/// Запись undo-стека (снапшот до изменения) для планирования отката.
package struct RollbackUndoEntryRef: Equatable, Sendable, Codable {
    package let id: String
    package let path: String
    package let snapshotID: String?
    package let actionType: String
    package let canUndo: Bool
    package let createdAt: Double
    /// Номер сообщения модели, во время которого сделана правка. nil — старая
    /// запись без привязки; для неё остаётся сравнение по времени.
    package let messageID: String?

    package init(id: String, path: String, snapshotID: String?, actionType: String,
         canUndo: Bool, createdAt: Double, messageID: String? = nil) {
        self.id = id
        self.path = path
        self.snapshotID = snapshotID
        self.actionType = actionType
        self.canUndo = canUndo
        self.createdAt = createdAt
        self.messageID = messageID
    }
}

/// Необратимое действие агента (например, run_command), случившееся после
/// целевого запроса. Привязка к сообщению позволяет вычислить границу
/// безопасного отката.
package struct IrreversibleAgentAction: Equatable, Sendable, Codable {
    package let messageID: String
    package let toolName: String

    package init(messageID: String, toolName: String) {
        self.messageID = messageID
        self.toolName = toolName
    }
}

/// Статус шага отката.
package enum RollbackStepStatus: String, Sendable, Equatable, Codable {
    case done
    case blocked
}

/// Один шаг отката: либо восстановление файла из снапшота, либо
/// блокировка (необратимое действие / потерянный снапшот).
package struct RollbackStep: Equatable, Sendable, Codable {
    package let entryID: String?
    package let snapshotID: String?
    package let path: String
    package let actionType: String
    package let status: RollbackStepStatus
    package let reason: String?

    package init(entryID: String? = nil, snapshotID: String? = nil, path: String, actionType: String, status: RollbackStepStatus, reason: String? = nil) {
        self.entryID = entryID
        self.snapshotID = snapshotID
        self.path = path
        self.actionType = actionType
        self.status = status
        self.reason = reason
    }
}

/// План отката диалога к целевому запросу.
package struct RollbackPlan: Equatable, Sendable, Codable {
    package let targetMessageID: String

    /// true — откат полный (можно вернуть состояние ровно к моменту запроса).
    package let full: Bool

    /// Шаги отката (выполняемые и заблокированные).
    package let steps: [RollbackStep]

    /// ID последнего ВИДИМОГО сообщения после урезания диалога. При полном
    /// откате — сам целевой запрос; при частичном — сообщение перед первым
    /// необратимым барьером.
    package let visibilityCutMessageID: String?

    /// Причина, почему дальше откатить нельзя (при частичном откате).
    package let stopReason: String?

    /// При полном откате последнего запроса — текст, который нужно вернуть
    /// в окно ввода промпта (сам запрос исчезает из чата).
    package let promptRestore: String?

    package init(targetMessageID: String, full: Bool, steps: [RollbackStep], visibilityCutMessageID: String? = nil, stopReason: String? = nil, promptRestore: String? = nil) {
        self.targetMessageID = targetMessageID
        self.full = full
        self.steps = steps
        self.visibilityCutMessageID = visibilityCutMessageID
        self.stopReason = stopReason
        self.promptRestore = promptRestore
    }
}

/// Дифф файла для наглядного показа (стиль VSCode: до/после).
package struct RollbackFileDiff: Equatable, Sendable, Codable {
    package let path: String
    package let before: String
    package let after: String

    package init(path: String, before: String, after: String) {
        self.path = path
        self.before = before
        self.after = after
    }
}

/// Стадия отката для отчёта (что делали и как получилось).
package struct RollbackStage: Equatable, Sendable, Codable {
    package let title: String
    package let success: Bool
    package let detail: String

    package init(title: String, success: Bool, detail: String) {
        self.title = title
        self.success = success
        self.detail = detail
    }
}

/// Полный отчёт об откате — данные для чипа и диалога.
package struct RollbackReport: Equatable, Sendable, Codable {
    package let plan: RollbackPlan
    package let stages: [RollbackStage]
    package let diffs: [RollbackFileDiff]
    /// Финальная ошибка, если откат завершился сбоем.
    package let error: String?

    package init(plan: RollbackPlan, stages: [RollbackStage], diffs: [RollbackFileDiff], error: String? = nil) {
        self.plan = plan
        self.stages = stages
        self.diffs = diffs
        self.error = error
    }
}

/// Данные оранжевого чипа отката в чате.
package struct RollbackChipData: Equatable, Sendable, Codable {
    package let createdAt: Date
    package let full: Bool
    package let summary: String
    package let report: RollbackReport

    package init(createdAt: Date, full: Bool, summary: String, report: RollbackReport) {
        self.createdAt = createdAt
        self.full = full
        self.summary = summary
        self.report = report
    }
}

/// Вердикт внутренней модели-аудитора отката.
package struct RollbackVerdict: Equatable, Sendable, Codable {
    package let canRollback: Bool
    package let irreversible: [String]
    package let stopAtMessageID: String?
    package let valid: Bool

    package init(canRollback: Bool, irreversible: [String], stopAtMessageID: String? = nil, valid: Bool) {
        self.canRollback = canRollback
        self.irreversible = irreversible
        self.stopAtMessageID = stopAtMessageID
        self.valid = valid
    }
}

/// Кодирование/декодирование данных чипа отката в текст системного
/// сообщения: `[ROLLBACK_CHIP]\n<JSON>`. Чистая функция, покрыта тестами.
package enum RollbackChipCodec {

    package static let marker = "[ROLLBACK_CHIP]"

    /// - Input: `data` — данные чипа.
    /// - Output: строка с маркером и JSON или nil.
    /// - What: кодирует чип для вставки в контент сообщения.
    /// - Dependencies: `marker`, `JSONEncoder`, `RollbackChipData`.
    package static func encode(_ data: RollbackChipData) -> String? {
        guard let json = try? JSONEncoder().encode(data),
              let text = String(data: json, encoding: .utf8) else { return nil }
        return marker + "\n" + text
    }

    /// - Input: `content` — контент сообщения.
    /// - Output: чип или nil, если маркера/JSON нет.
    /// - What: проверяет маркер и декодирует тело.
    /// - Dependencies: `marker`, `JSONDecoder`, `RollbackChipData`.
    package static func decode(from content: String) -> RollbackChipData? {
        guard content.hasPrefix(marker) else { return nil }
        let body = content.dropFirst(marker.count)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = body.data(using: .utf8),
              let chip = try? JSONDecoder().decode(RollbackChipData.self, from: data) else {
            return nil
        }
        return chip
    }
}
