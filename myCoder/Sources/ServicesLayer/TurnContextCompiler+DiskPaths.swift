import Foundation
import MyCoderCore
import MyCoderStorage

extension TurnContextCompiler {
    /// Сводка задачи без ссылок на файлы, которых нет на диске (книга, п. 1.6).
    ///
    /// В «Артефакты» попадают файлы, которые называл пользователь или писала
    /// модель в прошлых ходах. После удаления или переименования файла мимо
    /// чата (в том числе после повторного открытия сессии) сводка продолжала
    /// подставлять старый путь.
    ///
    /// - Input: сводка задачи и проверка «файл есть на диске» для пути из неё.
    /// - Output: текст сводки, где остались только существующие артефакты;
    ///   отсутствующие не названы, а только посчитаны одной строкой.
    /// - What: сохранённая сводка не меняется — фильтр действует на один ход.
    ///   Счётчик говорит модели, что часть файлов удалена, переименована или
    ///   ещё не создана, не подставляя устаревший путь.
    /// - Dependencies: `TaskLedger.summaryText`.
    static func liveLedgerSummary(_ ledger: TaskLedger, language: AppLanguage = .russian, exists: (String) -> Bool) -> String {
        var live = ledger
        live.artifacts = ledger.artifacts.filter(exists)
        let missing = ledger.artifacts.count - live.artifacts.count
        var text = live.summary(language: language)
        if missing > 0 {
            let note = language == .russian ? "- Файлов из истории задачи сейчас нет на диске: \(missing) "
                + "(удалены, переименованы или ещё не созданы); их старые пути не приводятся."
                : "- \(missing) files from task history are absent on disk. Old paths are omitted."
            text = text.isEmpty ? note : text + "\n" + note
        }
        return text
    }

    /// - Input: результат планировщика и проверка существования файла.
    /// - Output: строка плана запроса, где перечислены только существующие
    ///   файлы плана.
    /// - What: файл, удалённый между планированием и сборкой пакета, не
    ///   попадает в контекст и через строку плана (книга, п. 1.6).
    /// - Dependencies: `planTraceText`, `LocalQueryPlan`.
    static func livePlanTraceText(_ result: LocalQueryPlanResult, language: AppLanguage = .russian, exists: (String) -> Bool) -> String {
        guard let plan = result.plan, plan.files.contains(where: { !exists($0) }) else {
            return planTraceText(result, language: language)
        }
        let live = LocalQueryPlan(
            intent: plan.intent, terms: plan.terms, symbols: plan.symbols, files: plan.files.filter(exists),
            memoryTags: plan.memoryTags, questions: plan.questions, skills: plan.skills,
            instructions: plan.instructions, modules: plan.modules, fragments: plan.fragments,
            acceptance: plan.acceptance)
        let trimmed = LocalQueryPlanResult(plan: live, status: result.status, dropped: result.dropped)
        return planTraceText(trimmed, language: language)
    }
}
