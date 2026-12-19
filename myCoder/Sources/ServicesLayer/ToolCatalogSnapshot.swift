import Foundation
import CryptoKit

import MyCoderCore
import MyCoderStorage
/// Immutable per-turn description of the host capabilities. It is rebuilt from
/// current resources on every send; no cross-turn cache can hide a changed mode,
/// profile, installed skill or MCP configuration.
package struct ToolCatalogSnapshot {
    package let tools: [WebEmulatedTool]
    package let agentMode: AgentMode
    package let skillIDs: [String]
    package let mcpServerIDs: [String]

    package init(tools: [WebEmulatedTool], agentMode: AgentMode, skillIDs: [String], mcpServerIDs: [String]) {
        self.tools = tools
        self.agentMode = agentMode
        self.skillIDs = skillIDs
        self.mcpServerIDs = mcpServerIDs
    }

    /// Stable identity of the effective catalog. Input order is intentionally
    /// ignored: the same capabilities must produce the same revision.
    package var revision: String {
        let canonical = [
            agentMode.rawValue,
            tools.map(\.rawValue).sorted().joined(separator: ","),
            skillIDs.sorted().joined(separator: ","),
            mcpServerIDs.sorted().joined(separator: ",")
        ].joined(separator: "|")
        return SHA256.hash(data: Data(canonical.utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(12).description
    }

    /// Compact resource lines added to the prompt. Inputs are real installed
    /// names; output never claims that an MCP exposes a particular tool schema.
    package var text: String {
        var lines = ["Catalog revision: \(revision)", "Mode: \(agentMode.rawValue)"]
        if !skillIDs.isEmpty {
            let guidance = tools.contains(.skill)
                ? "Use the skill tool to list or read their current instructions."
                : "These names are for reference only."
            lines.append("Installed skills: \(skillIDs.sorted().joined(separator: ", ")). \(guidance) Do not assume they execute automatically.")
        }
        if !mcpServerIDs.isEmpty {
            lines.append("Installed MCP servers: \(mcpServerIDs.sorted().joined(separator: ", ")). These are configured resources, not emulated tool declarations; use only schemas actually supplied by the runtime and report connection errors.")
        }
        return lines.joined(separator: "\n")
    }
}

extension ToolInstructionGuide {
    /// Builds the detailed guide from the effective, mode-filtered tool set.
    /// Inputs are the selected profile/mode and actual resources; output is a
    /// fresh per-turn contract. Depends on WebEmulatedTool schemas and loaders.
    /// - Input: инструменты, режим, ресурсы и размер модели.
    /// - Output: текст контракта инструментов хода.
    /// - What: большой модели — подробная схема каждого инструмента,
    ///   маленькой — компактные строки без дублирования схем (книга, п. 1.7).
    /// - Dependencies: `WebEmulatedTool`, `PlanModeToolPolicy`, `ToolCatalogSnapshot`.
    package static func build(tools: [WebEmulatedTool] = WebEmulatedTool.allCases,
                      agentMode: AgentMode = .build,
                      skillIDs: [String] = [],
                      mcpServerIDs: [String] = [],
                      mcpTools: [MCPToolDescriptor] = [],
                      mcpUnavailable: [String] = [],
                      size: PromptSizeClass = .large) -> String {
        let allowed = tools.filter { PlanModeToolPolicy.advertises($0, mode: agentMode) }
        let snapshot = ToolCatalogSnapshot(
            tools: allowed, agentMode: agentMode,
            skillIDs: skillIDs, mcpServerIDs: mcpServerIDs
        )
        let listed = Set(allowed.map(\.rawValue))
        let onRequest = WebEmulatedTool.allCases
            .filter { !listed.contains($0.rawValue) }
            .map(\.rawValue).joined(separator: ", ")
        if size == .small {
            // Компактный контракт: схемы уже есть в преамбуле или у нативного
            // рантайма, поэтому маленькой модели достаточно одной строки на
            // инструмент (книга, п. 1.7).
            var lines = [
                snapshot.text,
                "Tool mini guide (compact):",
                "Only tools below are in this turn's contract. Call one with a JSON object in a tool fence and wait for tool_result.",
            ]
            lines.append(contentsOf: allowed.map { tool in
                "- \(tool.rawValue): \(compactNote(for: tool))"
            })
            return lines.joined(separator: "\n")
        }
        var protocolGuide = """
        \(snapshot.text)
        Tool mini guide:
        Only tools listed below are in this turn's emulated contract. Mode and host permissions still apply at execution time.
        Invoke a tool with a JSON object in a tool fence, then wait for the host's tool_result before deciding the next action:
        ```tool
        {"name": "read_file", "args": {"path": "Sources/Store.swift", "offset": "1", "limit": "80"}}
        ```
        Never report success before receiving the corresponding tool_result. Read errors, approval requests and truncation notices as execution outcomes; do not invent missing output or retry a mutating call blindly.
        Schemas below describe parameter names and meanings; angle-bracket values are placeholders. Omit optional parameters rather than sending placeholder text. Paths are relative to the configured working directory unless an absolute path is supplied; host validation still applies.
        Host permissions: at askBeforeChanges, file writes, checklist mutations, Git mutations and sub-agent requests require approval. At editAutomatically, every file edit and the whole todo/task checklist run without approval inside the project folder; a path outside the project folder asks the user first. Read-only tools and recognized read-only shell commands are allowed by the current gate. Other run_command calls require approval below fullAccess. Permission does not guarantee that a provider, browser session, skill, repository or external service is configured.
        """
        if !listed.contains("task") {
            protocolGuide = protocolGuide.replacingOccurrences(of: " and sub-agent requests", with: "")
        }
        if !listed.contains("run_command") {
            protocolGuide = protocolGuide.replacingOccurrences(of: " Other run_command calls require approval below fullAccess.", with: "")
        }
        if !listed.contains("read_file") {
            protocolGuide = protocolGuide.components(separatedBy: "\n").filter {
                !$0.contains("read_file") && !$0.hasPrefix("```")
            }.joined(separator: "\n")
        }
        var parts = [protocolGuide]
        // Правила кода (TDD, ≤600 строк, качество) больше не едут с каждым
        // контрактом инструментов: `TurnDelivery` подключает их модулем по
        // `HarnessDecision` хода — только когда разрешены правки. Порядок
        // работы с чек-листом остаётся здесь: это документация инструментов
        // чек-листа и нужна, только когда они в контракте.
        if allowed.contains(.todoWrite) {
            let workflow = HarnessPromptQuality.todoWorkflow.components(separatedBy: "\n").filter {
                HarnessDecisionLogic.missingTools(requiredBy: [$0], tools: allowed).isEmpty
            }
            parts.append(workflow.joined(separator: "\n"))
        }
        if !onRequest.isEmpty {
            // Честно: схем для них в этом ходе нет и «догрузки по запросу»
            // не существует. Инструменты подбираются заново под каждый запрос.
            parts.append("Not in this turn's contract: \(onRequest)")
        }
        parts.append(contentsOf: allowed.map { tool in
            let note = notes(for: tool).components(separatedBy: ". ").filter {
                HarnessDecisionLogic.missingTools(requiredBy: [$0], tools: allowed).isEmpty
            }.joined(separator: ". ")
            return "### \(tool.rawValue)\n\(tool.description(for: allowed))\nArguments: \(tool.argumentSchema)\n\(note)"
        })
        // MCP-тулы реального рантайма: квалифицированные имена и живые
        // схемы из tools/list. Раздел появляется только когда серверы
        // реально подключились в этом ходу (mcpTools непуст).
        if !mcpTools.isEmpty {
            var section = [
                "## MCP tools (qualified names)",
                "Call them exactly like built-in tools, with the qualified name in the \"name\" field of the ```tool block. The host executes them on the named MCP server and returns the real result."
            ]
            for tool in mcpTools.sorted(by: { $0.qualifiedName < $1.qualifiedName }) {
                section.append("### \(tool.qualifiedName)\nServer: \(tool.serverID). \(tool.description)\nArguments: \(tool.inputSchemaJSON)")
            }
            parts.append(section.joined(separator: "\n"))
        }
        if !mcpUnavailable.isEmpty {
            parts.append("MCP servers unavailable this turn: \(mcpUnavailable.sorted().joined(separator: "; ")). Do not claim their tools ran.")
        }
        return parts.joined(separator: "\n\n")
    }
}
