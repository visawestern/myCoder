import Foundation

import MyCoderCore
import MyCoderStorage
/// A proposed outcome for a new directive, before deterministic clamping.
package struct IntakeProposal: Equatable {
    package var disposition: ExpectedTask.Disposition
    package var reason: String
    package var targetFiles: Set<String>
    /// Target files that overlap the running turn, filled by `clamp`.
    package var conflictFiles: Set<String> = []
    package var parallelPrompt: String?
    package var verifyPrompt: String?
    package var gateCommit: Bool
    /// Условие отложенной отправки из ответа планировщика (owner 2026-12-11).
    package var deferTrigger: ExpectedTask.DeferTrigger? = nil

    package init(disposition: ExpectedTask.Disposition, reason: String, targetFiles: Set<String>, conflictFiles: Set<String> = [], parallelPrompt: String? = nil, verifyPrompt: String? = nil, gateCommit: Bool, deferTrigger: ExpectedTask.DeferTrigger? = nil) {
        self.disposition = disposition
        self.reason = reason
        self.targetFiles = targetFiles
        self.conflictFiles = conflictFiles
        self.parallelPrompt = parallelPrompt
        self.verifyPrompt = verifyPrompt
        self.gateCommit = gateCommit
        self.deferTrigger = deferTrigger
    }

}

/// The orchestrator model proposes, this logic disposes: every proposal is
/// clamped by hard rules so a bad or manipulated model answer can never
/// corrupt the running turn, exceed the concurrency budget or auto-approve a
/// critical action.
package enum OrchestratorIntakeLogic {

    package static let maxReasonLength = 300

    /// Statuses that occupy a parallel slot.
    package static let activeStatuses: Set<ExpectedTask.Status> = [
        .assessing, .runningParallel, .verifying,
    ]

    ///   the project root, the concurrency cap, whether isolated worktrees are
    ///   available, and the critical-text predicate.
    ///   disjoint files, a non-mutating directive (or worktree isolation) and
    ///   a free slot; everything else is deferred, never dropped.
    /// - Input: the model's proposal, the directive text, the work snapshot,
    /// - Output: a proposal that respects every invariant.
    /// - What: critical text runs only in the main flow; a parallel run needs
    /// - Dependencies: TaskConflictLogic, OrchestratorAutoAnswerLogic, activeStatuses
    package static func clamp(_ proposal: IntakeProposal,
                      taskText: String,
                      snapshot: ChatWorkSnapshot,
                      projectRoot: String,
                      maxParallelTasks: Int = 3,
                      worktreeMode: Bool = false,
                      criticalText: (String) -> Bool = OrchestratorAutoAnswerLogic.isCriticalText)
        -> IntakeProposal {
        var result = proposal
        result.reason = String(proposal.reason.prefix(maxReasonLength))

        let trimmed = taskText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            result.disposition = .none
            result.reason = "empty directive"
            return result
        }

        let idle = !snapshot.isLoading && snapshot.currentToolName == nil

        // Директиву написал сам пользователь, поэтому «спросить вас» на ней
        // лишнее (owner 2026-12-13): карточка висела без кнопки запуска.
        // Критичная директива идёт только в основной поток (никогда в фон):
        // сразу на пустом чате или после текущего хода. Опасные команды
        // внутри неё по-прежнему останавливает карточка одобрения.
        if criticalText(trimmed) {
            result.disposition = idle ? .inline : .deferToCheckpoint
            result.deferTrigger = idle ? nil : .afterMainTurn
            result.reason = "critical directive: main flow only, command guards still apply"
            return result
        }

        // Директива владельца (2026-12-11): на ПУСТОМ чате отложенная
        // директива обязана выполниться в основном потоке — иначе она
        // висит в очереди вечно: parallel-мутации без worktree морозились
        // и на простаивающем чате, а planner-defer повторялся на каждом
        // чекпоинте.
        if idle, result.disposition == .deferToCheckpoint || result.disposition == .parallel {
            result.disposition = .inline
            result.reason = "chat is idle: run the directive in the main flow"
            result.deferTrigger = nil
            return result
        }

        // Любая отложенная директива получает конкретное условие (owner
        // 2026-12-13). Раньше триггер ставился только по словам в причине:
        // fallback упавшего планировщика («the orchestrator could not
        // assess the directive») условия не получал, `shouldExecuteNow`
        // такую задачу никогда не исполнял, и каждый чекпоинт снова звал
        // упавший планировщик — сообщение висело вечно, владелец отправлял
        // его принудительно. Отложка без условия запрещена: по умолчанию
        // ждём окончания основного хода, чекпоинт исполнит её
        // детерминированно (`shouldExecuteNow`), без перепланирования.
        if result.disposition == .deferToCheckpoint && result.deferTrigger == nil {
            result.deferTrigger = .afterMainTurn
        }

        guard result.disposition == .parallel else { return result }

        // F4 (owner 2026-12-12): фон — только когда он не влияет на
        // последовательность действий. Директива, продолжающая текущую
        // работу («ещё», «также», «после этого», «в том же»), идёт в
        // основной поток следом за ходом — как очередь сообщений opencode.
        if refersToRunningWork(trimmed) {
            result.disposition = .inline
            result.reason = "the directive continues the running work: queue it in the main flow"
            result.deferTrigger = nil
            return result
        }

        let normalizedTargets = TaskConflictLogic.normalize(
            result.targetFiles, projectRoot: projectRoot)
        // Неизвестные цели — нельзя доказать независимость от хода: итог
        // фонового чтения мог бы опереться на полуправленные файлы.
        if normalizedTargets.isEmpty && !worktreeMode {
            result.disposition = .deferToCheckpoint
            result.deferTrigger = .afterMainTurn
            result.reason = "unknown target files: run after the main turn"
            return result
        }
        // Тронутые файлы хода приходят сырыми аргументами инструментов
        // (обычно относительными): без нормализации пересечение с целями
        // не находилось, и параллельная запись в тот же файл разрешалась (F-WT-3).
        let normalizedTouched = TaskConflictLogic.normalize(
            snapshot.filesTouchedThisTurn, projectRoot: projectRoot)
        let mutationIntent = TaskConflictLogic.isMutationIntent(trimmed)

        guard TaskConflictLogic.mayRunInParallel(
            targets: normalizedTargets,
            touched: normalizedTouched,
            mutationIntent: mutationIntent,
            worktreeMode: worktreeMode
        ) else {
            result.disposition = .deferToCheckpoint
            // Clamp-отложка (мутация без worktree / пересечение с ходом):
            // условие — окончание основного хода (owner 2026-12-11).
            result.deferTrigger = .afterMainTurn
            if mutationIntent && !worktreeMode {
                result.reason = "the directive changes files: wait for the running turn to finish"
            } else if mutationIntent && normalizedTargets.isEmpty {
                result.reason = "unknown target files: treated as a conflict"
            } else {
                result.reason = "files overlap the running turn"
            }
            result.conflictFiles = TaskConflictLogic.overlap(
                targets: normalizedTargets, touched: normalizedTouched)
            return result
        }

        let activeCount = snapshot.expectedTasks.filter {
            activeStatuses.contains($0.status)
        }.count
        guard activeCount < maxParallelTasks else {
            result.disposition = .deferToCheckpoint
            // P5 (ревью 2026-12-13): без условия `shouldExecuteNow` эту
            // отложку никогда не исполнял, и директива висела в очереди.
            result.deferTrigger = .afterMainTurn
            result.reason = "parallel limit reached (\(maxParallelTasks))"
            return result
        }

        return result
    }

    /// Слова, которыми директива продолжает уже идущую работу.
    package static let continuationMarkers: [String] = [
        "ещё ", "еще ", "также", "так же", "тоже", "заодно", "после этого", "потом ",
        "в том же", "в этом же", "там же", "дальше", "продолж", "доделай", "вместо этого",
        "стоп", "погоди", "подожди",
        "also ", "as well", "then ", "after that", "instead", "same file", "continue", "stop",
    ]

    /// Продолжает ли директива текущую работу основного хода.
    ///
    /// - Input: текст директивы.
    /// - Output: true, если текст ссылается на идущую работу.
    /// - What: F4 — такая директива меняет последовательность хода и
    ///   не может уйти в параллельного воркера.
    /// - Dependencies: `continuationMarkers`.
    package static func refersToRunningWork(_ text: String) -> Bool {
        let lower = " " + text.lowercased() + " "
        return continuationMarkers.contains { lower.contains($0) }
    }

    /// - Input: задача и снимок чата.
    /// - Output: true, когда отложенная по условию директива исполнима теперь:
    ///   пометка after_main_turn и чат свободен (не стримится, нет текущего инструмента).
    /// - What: детерминированная проверка условия без перепланирования моделью
    ///   (директива владельца 2026-12-11: задача остаётся в очереди с пометкой).
    /// - Dependencies: `ExpectedTask.DeferTrigger`, `ChatWorkSnapshot`.
    package static func shouldExecuteNow(_ task: ExpectedTask, snapshot: ChatWorkSnapshot) -> Bool {
        task.deferTrigger == .afterMainTurn
            && !snapshot.isLoading
            && snapshot.currentToolName == nil
    }
}
