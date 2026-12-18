import Foundation

import MyCoderCore
import MyCoderStorage
/// Политика тулов в режимах «План» и «Compose».
///
/// Оба режима — только для чтения: запросы на безопасность/одобрения
/// (промпты пользователю) показывать НЕ нужно (директива 2026-10-30,
/// расширена на compose 2026-11-05). Мутирующие тулы (write_file/edit_file/
/// patch/git-коммиты/todo_write/task_* и т.п.) и пишущие шелл-команды
/// отклоняются без вопроса — модели возвращается текст-отказ, как в
/// opencode plan-агенте (права edit/write/patch запрещены). Только
/// читающие команды (включая баш-тулы вроде `ls`/`grep`/`git status`)
/// выполняются как обычно.
///
/// Исключение (директива 2026-11-08): в режиме «План» модель ВЕДЁТ план —
/// создание и обновление шагов плана (task_create/task_update/todo_write)
/// разрешено, потому что они не изменяют состояние проекта, а лишь
/// планировочную структуру. В compose эти тулы остаются запрещёнными.
package enum PlanModeToolPolicy {

    /// - Input: инструмент и режим хода.
    /// - Output: допускается ли публикация схемы хотя бы для разрешённой формы вызова.
    /// - What: проверяет запись в памяти плана и чтение командой без побочных эффектов.
    /// - Dependencies: decision(for:mode:).
    package static func advertises(_ tool: WebEmulatedTool, mode: AgentMode) -> Bool {
        let probe: [String: String]
        switch tool {
        case .writeFile, .appendFile, .editFile: probe = ["path": "plan.md"]
        case .runCommand: probe = ["command": "pwd"]
        default: probe = [:]
        }
        return decision(for: WebToolCall(name: tool.rawValue, arguments: probe), mode: mode) == .execute
    }

    package enum Decision: Equatable {
        case execute
        case deny(reason: String)
    }

    /// Видимое объяснение отказа для модели.
    package static let deniedReason =
        "Plan mode is read-only: this tool call was not executed. Switch to build mode to make changes."

    /// Отказ записи НЕ-планового файла в plan-режиме (директива владельца):
    /// файл не пишется ни на диск, ни в память — модель останавливается и
    /// просит пользователя переключить её в Coding mode.
    package static let stopAndAskToSwitchReason =
        "Plan mode: this is not a plan file, so it was NOT written to memory. STOP. Ask the user to switch to Coding mode to make this change, then continue there. In Plan mode only plan files (for example plan.md, docs/detailed-plan.md, or plan:// paths) may be written, and only into this chat's memory."

    /// Виртуальные plan-файлы нельзя запускать: их нет на диске.
    package static let virtualExecutionDeniedReason =
        "Plan workspace files (plan://) exist only in this chat's memory: they cannot be executed or read by shell commands. Use read_file/list_dir/grep with plan:// paths instead."

    /// Признак режима только для чтения (plan и compose).
    /// - Input: `mode` — AgentMode
    /// - Output: Bool
    /// - What: Признак режима только для чтения (plan и compose).
    /// - Dependencies: `AgentMode`
    package static func isReadOnlyMode(_ mode: AgentMode) -> Bool {
        mode == .plan || mode == .compose
    }

    /// - Input: `call` — вызов инструмента; `mode` — режим агента.
    /// - Output: `.execute` или решение о запрете/подтверждении.
    /// - What: в read-only режиме канонизирует тул и fail-closed для неизвестных.
    /// - Dependencies: `isReadOnlyMode`, `WebToolProtocolEmulator.canonicalized`, `WebEmulatedTool`, `Decision`.
    package static func decision(for call: WebToolCall, mode: AgentMode) -> Decision {
        guard isReadOnlyMode(mode) else { return .execute }

        // Канонизируем алиасы (например "Bash" → run_command) и имя тула.
        let call = WebToolProtocolEmulator.canonicalized(call)
        guard let tool = WebEmulatedTool(rawValue: call.name) else {
            // Неизвестный тул в read-only режиме — fail closed.
            return .deny(reason: deniedReason)
        }

        switch tool {
        // Запись файлов в plan-режиме (правило владельца): файлы ПЛАНА
        // (plan.md, docs/detailed-plan.md, plan://…) хост уводит в память
        // чата; любой НЕ-плановый путь отклоняется с требованием остановиться
        // и попросить пользователя переключить модель в Coding mode — в
        // память он НЕ пишется. В compose — строгий запрет всего.
        case .writeFile, .appendFile, .editFile:
            if mode == .plan {
                let args = WebToolProtocolEmulator.normalizedArguments(for: tool, from: call.arguments)
                let path = args["path"] ?? ""
                return PlanFilePathLogic.isPlanFile(path)
                    ? .execute
                    : .deny(reason: stopAndAskToSwitchReason)
            }
            return .deny(reason: deniedReason)

        // Мутирующие тулы (гит, сабагенты) — всегда отклоняются без
        // вопроса в обоих read-only режимах.
        case .gitBranch, .gitCheckout, .gitCommit,
             .gitPush, .gitPull, .gitInit, .task:
            return .deny(reason: deniedReason)

        // Планировочные тулы: в plan-режиме модель ведёт план (создание/
        // обновление шагов), в compose они запрещены (строгий read-only).
        case .todoWrite, .taskCreate, .taskUpdate:
            if mode == .plan {
                return .execute
            }
            return .deny(reason: deniedReason)

        // Шелл: только читающие команды. Пишущие — отклоняются.
        case .runCommand:
            let args = WebToolProtocolEmulator.normalizedArguments(for: .runCommand, from: call.arguments)
            let command = args["command"] ?? ""
            if command.contains(PlanWorkspacePath.scheme) {
                return .deny(reason: virtualExecutionDeniedReason)
            }
            return WebToolAccessGate.isReadOnlyCommand(command) ? .execute : .deny(reason: deniedReason)

        // browser_fetch со `script`/`click` действует на сайте от имени
        // пользователя — это не чтение (аудит 2026-12-11, F06).
        case .browserFetch:
            let args = WebToolProtocolEmulator.normalizedArguments(for: .browserFetch, from: call.arguments)
            return WebToolAccessGate.browserFetchInteracts(args) ? .deny(reason: deniedReason) : .execute

        // Read-only тулы (read_file/list_dir/grep/glob/git_status/git_log/
        // git_diff/todo_read/code_search/read_symbol/web_fetch/browser_fetch/
        // skill/task_list) — выполняются как обычно.
        default:
            return .execute
        }
    }

    /// Должен ли планировочный тул в plan-режиме обойти гейт одобрения.
    ///
    /// Планировочные тулы (`task_create`/`task_update`/`todo_write`) меняют
    /// только чек-лист плана, не проект. На уровне доступа «Спрашивать перед
    /// изменениями» `WebToolAccessGate` относит их к мутирующим и просит
    /// одобрение — цикл агента останавливался на карточке одобрения (живой
    /// дефект 2026-11-08). В plan-режиме такие вызовы исполняются сразу;
    /// в остальных режимах гейт работает как раньше.
    /// - Input: `call` — WebToolCall, `mode` — AgentMode
    /// - Output: Bool
    /// - What: Должен ли планировочный тул в plan-режиме обойти гейт одобрения.
    /// - Dependencies: `WebToolCall`, `AgentMode`, `WebToolProtocolEmulator.canonicalized`, `WebEmulatedTool`, `WebToolProtocolEmulator.normalizedArguments`, `PlanFilePathLogic.isPlanFile`
    package static func bypassesApproval(for call: WebToolCall, mode: AgentMode) -> Bool {
        guard mode == .plan else { return false }
        let call = WebToolProtocolEmulator.canonicalized(call)
        guard let tool = WebEmulatedTool(rawValue: call.name) else { return false }
        switch tool {
        case .todoWrite, .taskCreate, .taskUpdate:
            return true
        case .writeFile, .appendFile, .editFile:
            // В plan-режиме без одобрения — только запись ФАЙЛОВ ПЛАНА в
            // память чата; не-плановые пути отклоняет decision() выше.
            let args = WebToolProtocolEmulator.normalizedArguments(for: tool, from: call.arguments)
            return PlanFilePathLogic.isPlanFile(args["path"] ?? "")
        default:
            return false
        }
    }
}
