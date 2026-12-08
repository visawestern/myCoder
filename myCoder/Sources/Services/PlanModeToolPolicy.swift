import Foundation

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
enum PlanModeToolPolicy {

    enum Decision: Equatable {
        case execute
        case deny(reason: String)
    }

    /// Видимое объяснение отказа для модели.
    static let deniedReason =
        "Plan mode is read-only: this tool call was not executed. Switch to build mode to make changes."

    /// Виртуальные plan-файлы нельзя запускать: их нет на диске.
    static let virtualExecutionDeniedReason =
        "Plan workspace files (plan://) exist only in this chat's memory: they cannot be executed or read by shell commands. Use read_file/list_dir/grep with plan:// paths instead."

    /// Признак режима только для чтения (plan и compose).
    static func isReadOnlyMode(_ mode: AgentMode) -> Bool {
        mode == .plan || mode == .compose
    }

    static func decision(for call: WebToolCall, mode: AgentMode) -> Decision {
        guard isReadOnlyMode(mode) else { return .execute }

        // Канонизируем алиасы (например "Bash" → run_command) и имя тула.
        let call = WebToolProtocolEmulator.canonicalized(call)
        guard let tool = WebEmulatedTool(rawValue: call.name) else {
            // Неизвестный тул в read-only режиме — fail closed.
            return .deny(reason: deniedReason)
        }

        switch tool {
        // Виртуальная plan-папка: в plan-режиме write/edit по plan://
        // разрешены (память чата, не диск); в compose — строгий запрет.
        case .writeFile, .editFile:
            let path = WebToolProtocolEmulator.normalizedArguments(for: tool, from: call.arguments)["path"] ?? ""
            if mode == .plan, PlanWorkspacePath.isVirtual(path) {
                return .execute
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
    static func bypassesApproval(for call: WebToolCall, mode: AgentMode) -> Bool {
        guard mode == .plan else { return false }
        let call = WebToolProtocolEmulator.canonicalized(call)
        guard let tool = WebEmulatedTool(rawValue: call.name) else { return false }
        switch tool {
        case .todoWrite, .taskCreate, .taskUpdate:
            return true
        case .writeFile, .editFile:
            // Виртуальные plan-файлы не трогают диск — вопрос не нужен.
            let path = WebToolProtocolEmulator.normalizedArguments(for: tool, from: call.arguments)["path"] ?? ""
            return PlanWorkspacePath.isVirtual(path)
        default:
            return false
        }
    }
}
