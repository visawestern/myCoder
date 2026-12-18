import Foundation

import MyCoderCore
import MyCoderStorage
/// Orchestrates one local compilation: project board → local model → validated
/// atomic task. Everything here runs on the user's machine and is free.
package struct LocalTaskCompilerService {
    package struct CompiledTask: Equatable {
        package let task: AtomicTask
        /// The local model that produced the task.
        package let model: String
        /// The real code the task points at, with the file's own line numbers.
        package let context: String

        package init(task: AtomicTask, model: String, context: String) {
            self.task = task
            self.model = model
            self.context = context
        }
    }

    package let board: ContextBoard
    package let runner: LocalModelRunner

    package init(board: ContextBoard, runner: LocalModelRunner) {
        self.board = board
        self.runner = runner
    }

    /// - Input: запрос, нода плана, корень проекта.
    /// - Output: скомпилированная задача.
    /// - What: строит промпт и прогоняет его через runner.
    /// - Dependencies: `LocalCompilerPromptBuilder`, `runner`, `CompiledTask`.
    package func compile(userRequest: String, planNode: PlanTodoItem?, projectRoot: String) async throws -> CompiledTask {
        let prompt = LocalCompilerPromptBuilder.build(
            userRequest: userRequest,
            board: board,
            planNode: planNode
        )
        let outcome = try await runner.run(prompt: prompt.user, system: prompt.system)
        let task = try AtomicTaskParser.parse(outcome.text)
        try Self.validate(task: task, board: board)
        let context = try ContextMaterializer.materialize(task: task, projectRoot: projectRoot)
        return CompiledTask(task: task, model: outcome.candidate.model, context: context)
    }

    /// The local model must point at files that really exist in the project.
    /// A wrong path is an error, not something we silently drop (D4).
    /// - Input: `task` — AtomicTask, `board` — ContextBoard
    /// - Output: нет
    /// - What: The local model must point at files that really exist in the project. A wrong path is an error, not something we silently drop (D4).
    /// - Dependencies: `AtomicTask`, `ContextBoard`, `LocalCompilerError.unknownReference`
    package static func validate(task: AtomicTask, board: ContextBoard) throws {
        let known = Set(board.entries.map(\.path))
        for reference in task.refs where !known.contains(reference.path) {
            throw LocalCompilerError.unknownReference(path: reference.path)
        }
    }
}
