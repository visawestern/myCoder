import Foundation

import MyCoderCore
import MyCoderStorage
/// Системный промпт режимов «План» и «Compose».
///
/// Правила сверены с opencode v2.1.4 (plan-агент): режимы только для
/// чтения/обсуждения; файлы плана создаются только по явной просьбе; по
/// просьбе реализовать изменения нужно сказать пользователю переключиться
/// на build-режим. Раньше режимы «План»/«Compose» использовали ТОТ ЖЕ
/// промпт, что и обычная отправка — исполнитель не знал, в каком он
/// режиме.
package enum PlanModePromptBuilder {

    /// Напоминание plan-режима. Строки-якоря совпадают с opencode v2.1.4
    /// (проверено strings-анализом бинарника): «You are in Plan mode.…»
    ///
    /// Дополнительно содержит руководство по работе с todo-тулами: в
    /// plan-режиме модель должна вести план через todo_read/task_list/
    /// task_create/task_update, а не прятать его в диалоге.
    /// - Input: `planDirectory` — String?
    /// - Output: String
    /// - What: Напоминание plan-режима. Строки-якоря совпадают с opencode v2.1.4 (проверено strings-анализом бинарника): «You are in Plan mode.…»
    /// - Dependencies: `You`, `Plan`, `Discuss`, `Do`, `When`, `PLAN`
    package static func systemReminder(planDirectory: String? = nil,
                                       conversationFirst: Bool = false) -> String {
        let pathBoundary = conversationFirst
            ? "the host still enforces scope and permission rules"
            : "paths outside the project are blocked"
        let text = """
        You are in Plan mode. Discuss the plan with the user directly in the conversation. Do not create or update plan files unless the user explicitly asks you to. When a detailed plan file helps, write it with the normal write_file/edit_file tools and a PLAN path (for example plan.md or docs/detailed-plan.md, or a plan:// path): the host stores plan files only in this chat's memory — nothing reaches the project disk, and you read them back with the same path. Project files are NEVER redirected: a write to any non-plan path is rejected and stored nowhere. When you need to change a project file, STOP, tell the user, and ask them to switch you to Coding mode. Virtual plan files can NEVER be executed or read through shell commands; \(pathBoundary).

        You remain in Plan mode until the user switches agents. If the user asks you to implement changes, do not do so. Tell them they need to switch agents.
        """
        let checklist = conversationFirst
            ? "Use todo tools (todo_read or task_list, task_create / task_update) only for an established task whose plan actually needs tracking. Do not invent a draft plan, query tools, or inspect the environment just to answer an ordinary question. A known plan can still be discussed and updated when requested. Do not edit source files in this mode."
            : "Maintain the draft plan with the todo tools: read the current state with todo_read (or task_list), and record new steps with task_create / task_update so the plan stays in sync as you and the user refine it. Do not edit source files in this mode."
        return text + "\n\n" + checklist
    }

    /// Напоминание compose-режима. Сочинение текста/контента без изменений
    /// файлов проекта: read-only политика та же, что в plan.
    /// - Input: нет
    /// - Output: String
    /// - What: Напоминание compose-режима. Сочинение текста/контента без изменений файлов проекта: read-only политика та же, что в plan.
    /// - Dependencies: `You`, `Compose`, `This`, `If`
    package static func composeReminder() -> String {
        """
        You are in Compose mode. You compose writing content, prose, and documents for the user. This mode is read-only: you do not create or edit project files, run mutating shell commands, or change settings. If the user asks for file edits or implementation, tell them to switch to build mode.
        """
    }

    /// Adds the mode contract. Plan/Compose reminders are appended after the
    /// transport-specific catalog, so the latest read-only rules take priority.
    /// - Input: `agentMode` — AgentMode, `baseSystemPrompt` — String
    /// - Output: String
    /// - What: Adds the mode contract. Plan/Compose reminders are appended after the transport-specific catalog, so the latest read-only rules take priority.
    /// - Dependencies: `AgentMode`
    package static func resolve(agentMode: AgentMode, baseSystemPrompt: String,
                                tools: [WebEmulatedTool] = WebEmulatedTool.allCases,
                                conversationFirst: Bool = false) -> String {
        let reminder: String?
        switch agentMode {
        case .plan:
            let full = systemReminder(conversationFirst: conversationFirst)
            if HarnessDecisionLogic.missingTools(requiredBy: [full], tools: tools).isEmpty {
                reminder = full
            } else if conversationFirst {
                reminder = "You are in Plan mode. Discuss an established plan when relevant to the conversation. Only use listed tools when an actual task needs them. Plan files stay in chat memory. Do not edit project files or execute plan files. Ask the user to switch to Coding mode before implementation."
            } else {
                reminder = "You are in Plan mode. Discuss the plan in chat. Use only listed tools. Plan files stay in chat memory. Do not edit project files or execute plan files. Ask the user to switch to Coding mode before implementation."
            }
        case .compose: reminder = composeReminder()
        case .build: reminder = nil
        }
        guard let reminder else { return baseSystemPrompt }
        return baseSystemPrompt + "\n\n" + reminder
    }
}
