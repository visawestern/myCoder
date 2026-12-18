import Foundation

import MyCoderCore
import MyCoderStorage
/// Asks the internal orchestrator model how to handle a directive that
/// arrived mid-turn, then clamps the answer deterministically.
///
/// The model proposes; `OrchestratorIntakeLogic` disposes. A garbage answer is
/// never treated as "go parallel": the fallback is always to defer.
package enum OrchestratorIntakePlanner {

    /// DI seam: tests inject a scripted model.
    package typealias Completer = ([DirectChatMessage]) async throws -> String

    package static let maxTargetFiles = 100
    package static let maxPathLength = 500

    ///   the project root, the concurrency cap, worktree availability, and an
    ///   optional model completer.
    /// - Input: the new task, the running chat snapshot, the UI language,
    /// - Output: a clamped proposal.
    /// - What: asks the model, parses, clamps
    /// - Dependencies: promptMessages, parse, OrchestratorIntakeLogic
    package static func assess(task: ExpectedTask,
                       snapshot: ChatWorkSnapshot,
                       language: AppLanguage,
                       projectRoot: String,
                       maxParallelTasks: Int = 3,
                       worktreeMode: Bool = false,
                       pointContextSummary: String? = nil,
                       complete: Completer? = nil) async -> IntakeProposal {
        let messages = promptMessages(task: task, snapshot: snapshot, language: language,
                                      pointContextSummary: pointContextSummary)
        let answer: String?
        do {
            if let complete {
                answer = try await complete(messages)
            } else {
                answer = try await InternalModelRunner.complete(messages: messages)
            }
        } catch {
            answer = nil
        }
        let proposal = answer.flatMap(parse) ?? IntakeProposal(
            disposition: .deferToCheckpoint,
            reason: "the orchestrator could not assess the directive",
            targetFiles: [],
            gateCommit: true,
            // Падение планировщика не должно оставлять директиву без
            // условия: ждём окончания хода, чекпоинт исполнит её без
            // повторного планирования (owner 2026-12-13).
            deferTrigger: .afterMainTurn
        )
        return OrchestratorIntakeLogic.clamp(
            proposal,
            taskText: task.text,
            snapshot: snapshot,
            projectRoot: projectRoot,
            maxParallelTasks: maxParallelTasks,
            worktreeMode: worktreeMode
        )
    }

    // MARK: - Prompt

    /// - Input: task, snapshot, language
    /// - Output: chat messages
    /// - What: assembles the request
    /// - Dependencies: systemPrompt, userContent
    package static func promptMessages(task: ExpectedTask,
                               snapshot: ChatWorkSnapshot,
                               language: AppLanguage,
                               pointContextSummary: String? = nil) -> [DirectChatMessage] {
        [DirectChatMessage(role: "system", content: systemPrompt(language: language)),
         DirectChatMessage(role: "user", content: userContent(task: task, snapshot: snapshot,
                                                              pointContextSummary: pointContextSummary))]
    }

    /// - Input: language
    /// - Output: instruction
    /// - What: JSON contract for the dispatcher
    /// - Dependencies: none
    package static func systemPrompt(language: AppLanguage) -> String {
        if language == .russian {
            return "Ты — диспетчер оркестратора myCoder. Тебе дают новую директиву пользователя и снимок текущей работы чата. "
                + "Реши, можно ли выполнить директиву параллельным read-only субагентом, не задевая текущие правки, или её нужно отложить/пустить в основной поток. "
                + "Сомневаешься — откладывай. Отвечай ТОЛЬКО JSON: "
                + "{\"disposition\":\"parallel|defer|inline|note|ask_user\",\"reason\":\"...\",\"targetFiles\":[\"...\"],"
                + "\"parallelPrompt\":\"...\",\"verifyPrompt\":\"...\",\"gateCommit\":true,\"deferTrigger\":\"after_main_turn\"}"
        }
        return "You are the dispatcher of the myCoder orchestrator. You get a new user directive and a snapshot of the running chat. "
            + "Decide whether it can run in a parallel read-only sub-agent without touching the running edits, or must be deferred / sent to the main flow. "
            + "When in doubt, defer. Reply with JSON ONLY: "
            + "{\"disposition\":\"parallel|defer|inline|note|ask_user\",\"reason\":\"...\",\"targetFiles\":[\"...\"],"
            + "\"parallelPrompt\":\"...\",\"verifyPrompt\":\"...\",\"gateCommit\":true,\"deferTrigger\":\"after_main_turn\"}"
    }

    /// - Input: task, snapshot
    /// - Output: text
    /// - What: directive plus compact work state
    /// - Dependencies: ChatWorkSnapshot
    package static func userContent(task: ExpectedTask, snapshot: ChatWorkSnapshot,
                            pointContextSummary: String? = nil) -> String {
        var lines: [String] = ["New directive:", task.text, "", "Running chat snapshot:"]
        lines.append("- turn running: \(snapshot.isLoading)")
        lines.append("- stage: \(snapshot.stage.rawValue)")
        if let tool = snapshot.currentToolName { lines.append("- current tool: \(tool)") }
        if !snapshot.filesTouchedThisTurn.isEmpty {
            lines.append("- files touched this turn: \(snapshot.filesTouchedThisTurn.sorted().joined(separator: ", "))")
        }
        if !snapshot.pendingApprovals.isEmpty {
            lines.append("- pending approvals: \(snapshot.pendingApprovals.map(\.tool).joined(separator: ", "))")
        }
        if !snapshot.runningSubagents.isEmpty {
            lines.append("- running sub-agents: \(snapshot.runningSubagents.map(\.title).joined(separator: ", "))")
        }
        if !snapshot.expectedTasks.isEmpty {
            lines.append("- expected tasks: \(snapshot.expectedTasks.map { "\($0.status.rawValue):\($0.text.prefix(40))" }.joined(separator: " | "))")
        }
        if let goal = snapshot.goalTitle { lines.append("- goal: \(goal)") }
        if let step = snapshot.goalStep { lines.append("- goal step: \(step)") }
        if let branch = snapshot.gitBranch { lines.append("- git branch: \(branch)") }
        // Файлы директивы по индексу — ДО вердикта (owner 14.12): диспетчер
        // сравнивает их с файлами идущего хода, а не гадает по тексту.
        if let pointContextSummary, !pointContextSummary.isEmpty {
            lines.append("- directive context (before verdict):")
            lines.append(pointContextSummary)
        }
        if !snapshot.gitDirtyFiles.isEmpty {
            lines.append("- dirty files: \(snapshot.gitDirtyFiles.sorted().prefix(30).joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Parsing

    ///   to defer; paths and reason are length-clamped.
    /// - Input: raw model answer (JSON possibly wrapped in prose).
    /// - Output: the proposal, or nil when nothing usable was found.
    /// - What: reads the first balanced JSON object; unknown disposition maps
    /// - Dependencies: WebToolProtocolEmulator.balancedJSONObject, mapDisposition
    package static func parse(_ text: String) -> IntakeProposal? {
        guard let start = text.firstIndex(of: "{"),
              let (object, _) = WebToolProtocolEmulator.balancedJSONObject(in: text, from: start),
              let data = object.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let disposition = mapDisposition(json["disposition"] as? String)
        let reason = String((json["reason"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(OrchestratorIntakeLogic.maxReasonLength))
        let paths = (json["targetFiles"] as? [Any] ?? [])
            .compactMap { $0 as? String }
            .map { String($0.prefix(maxPathLength)) }
            .filter { !$0.isEmpty }
            .prefix(maxTargetFiles)
        let parallelPrompt = (json["parallelPrompt"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let verifyPrompt = (json["verifyPrompt"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let gateCommit = json["gateCommit"] as? Bool ?? true
        let deferTrigger = (json["deferTrigger"] as? String)
            .flatMap { ExpectedTask.DeferTrigger(rawValue: $0) }
        return IntakeProposal(
            disposition: disposition,
            reason: reason,
            targetFiles: Set(paths),
            parallelPrompt: parallelPrompt,
            verifyPrompt: verifyPrompt,
            gateCommit: gateCommit,
            deferTrigger: deferTrigger
        )
    }

    /// - Input: raw disposition string from the model.
    /// - Output: a known disposition; anything unknown defers.
    /// - What: maps known aliases, unknown defers
    /// - Dependencies: none
    package static func mapDisposition(_ raw: String?) -> ExpectedTask.Disposition {
        switch (raw ?? "").lowercased().replacingOccurrences(of: "-", with: "_") {
        case "parallel": return .parallel
        case "inline", "main_flow", "mainflow": return .inline
        case "note", "note_only": return .noteOnly
        case "ask_user", "askuser", "escalate": return .askUser
        case "defer", "defer_to_checkpoint", "defer_to_check_point", "wait": return .deferToCheckpoint
        default: return .deferToCheckpoint
        }
    }
}
