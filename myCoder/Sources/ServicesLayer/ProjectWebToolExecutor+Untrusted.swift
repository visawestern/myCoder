import Foundation

import MyCoderCore
import MyCoderServicesLogging

/// Внешний вывод — недоверенный ввод модели (книга улучшений, п. 8.2).
/// Каждый путь хода (прямой цикл чата, веб-чат, `TurnEngine` ролей и
/// подагентов, API) исполняет инструменты через этот исполнитель, поэтому
/// пометка и учёт внешних чтений живут здесь, а не в каждом транспорте.
extension ProjectWebToolExecutor {
    /// Исполнить вызов и пометить внешний вывод.
    ///
    /// - Input: вызов, уже прошедший гейты `execute`.
    /// - Output: результат инструмента; вывод внешнего источника — внутри
    ///   `<untrusted source="…">…</untrusted>`.
    /// - What: учитывает тот же внешний источник, которым помечается вывод.
    ///   Уже распознанное чтение вне проекта действует на гейт так же, как
    ///   сетевой источник; первое такое чтение пишет предупреждение в консоль.
    /// - Dependencies: `dispatchTool`, `UntrustedToolOutput`,
    ///   `TurnUntrustedSources`, `ChatConsoleLog`.
    func run(_ call: WebToolCall) async -> String {
        // The final physical boundary also covers direct positive approval.
        if ListDirectoryPathArguments.isListDirectory(call.name),
           let violation = ListDirectoryPathArguments.violation(call.arguments) {
            return violation
        }
        // This receipt belongs only to this physical invocation, not to the returned text.
        var hostAttachment = false
        let result = await dispatchTool(call) { hostAttachment = true }
        guard capturedExecutionFence?.failure == nil else { return result }
        guard let source = untrustedSource(for: call) else {
            return result
        }
        let reviewed = assessedCommand && source == "run_command"
        let first = untrustedSources.record(source, assessedCommand: reviewed)
        if first && !reviewed {
            await recordConsole(UntrustedToolOutput.consoleWarning(source: source))
        }
        return UntrustedToolOutput.wrap(result, source: source, hostAttachment: hostAttachment)
    }

    /// Внешний источник вызова для этого исполнителя (книга, п. 8.2).
    ///
    /// - Input: вызов модели.
    /// - Output: метка источника (`web_fetch:…`, `mcp:…`, `read_file:/путь`)
    ///   или nil для доверенного вывода (проект, хост).
    /// - What: граница проекта — корень этого исполнителя, поэтому файл вне
    ///   проекта распознаётся одинаково в `run` и в `TurnEngine`.
    /// - Dependencies: `UntrustedToolOutput.source`.
    package func untrustedSource(for call: WebToolCall) -> String? {
        if ProjectContinuationEvidence.isScopedRead(call, scope: effectiveProjectSearchScope,
                                                     workingDirectory: projectRoot) { return nil }
        return UntrustedToolOutput.source(for: call, projectRoot: projectRoot)
    }

    /// Источник для `TurnEngine` (`TurnToolExecuting`).
    ///
    /// - Input: вызов инструмента.
    /// - Output: метка внешнего источника или nil.
    /// - What: граница проекта — корень исполнителя: файл вне него тоже
    ///   внешний источник, как и в `run` (книга, п. 8.2).
    /// - Dependencies: `untrustedSource(for:)`.
    package func externalSource(of call: WebToolCall) async -> String? {
        untrustedSource(for: call)
    }
}
