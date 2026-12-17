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
    /// - What: сетевой источник (веб, браузер, поиск, MCP) записывается в
    ///   `untrustedSources` хода — с этого момента мутирующие вызовы идут
    ///   через одобрение; первое такое чтение хода пишет предупреждение в
    ///   консоль чата.
    /// - Dependencies: `dispatchTool`, `UntrustedToolOutput`,
    ///   `TurnUntrustedSources`, `ChatConsoleLog`.
    func run(_ call: WebToolCall) async -> String {
        let result = await dispatchTool(call)
        guard let source = UntrustedToolOutput.source(for: call, projectRoot: projectRoot) else {
            return result
        }
        if UntrustedToolOutput.taintsTurn(call), untrustedSources.record(source) {
            await ChatConsoleLog.record(sessionId, UntrustedToolOutput.consoleWarning(source: source))
        }
        return UntrustedToolOutput.wrap(result, source: source)
    }
}
