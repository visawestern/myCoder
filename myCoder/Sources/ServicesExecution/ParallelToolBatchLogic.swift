import Foundation

import MyCoderCore
import MyCoderStorage
/// Допустимость параллельного исполнения в одном ответе модели
/// (owner 2026-12-08: «несколько тулов запускать параллельно»).
///
/// Параллельно идут только независимые вызовы: читающие инструменты,
/// ожидание/список фоновых задач и фоновая shell-команда (она стартует
/// процесс и сразу возвращает id). Мутации, интерактивные вопросы,
/// субагенты и синхронные shell-команды остаются последовательными —
/// у них есть порядок, одобрения или UI.
package enum ParallelToolBatchLogic {

    /// - Input: one model tool call.
    /// - Output: true when the call may run concurrently with siblings in the same reply.
    /// - What: classifies canonical tools: reads, background waits/lists and background shell starts are parallel; mutations, questions, subagents and synchronous shell stay sequential.
    /// - Dependencies: WebToolProtocolEmulator canonicalization/normalization.
    package static func isEligible(_ call: WebToolCall) -> Bool {
        let canonical = WebToolProtocolEmulator.canonicalized(call)
        guard let tool = WebEmulatedTool(rawValue: canonical.name) else { return false }
        switch tool {
        case .readFile, .listDir, .grep, .glob, .codeSearch, .readSymbol,
             .todoRead, .taskList, .skill, .webFetch, .webSearch,
             .waitBackground, .listBackground:
            return true
        case .runCommand:
            let args = WebToolProtocolEmulator.normalizedArguments(for: .runCommand, from: canonical.arguments)
            return WebToolProtocolEmulator.isTruthyFlag(args["background"])
        default:
            return false
        }
    }
}
