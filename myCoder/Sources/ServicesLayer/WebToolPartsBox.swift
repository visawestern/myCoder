import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Thread-safe accumulator for the tool-call parts of ONE assistant message
/// during a web-chat driver turn. The driver emits toolCall events from a
/// background task while the UI applies parts on the main actor; this box is
/// the shared source of truth so parts are appended (not lost) and the final
/// answer never wipes them.
/// Состояние под `Mutex` (книга, п. 4.2); внутри хранятся только `Sendable`
/// строки, `MessagePartContent` собирается уже вне замка.
package final class WebToolPartsBox: Sendable {

    /// Один вызов инструмента: `result == nil` — ещё выполняется.
    private struct ToolPart: Sendable {
        let partID: String
        let name: String
        let args: String
        let result: String?
    }

    private struct State: Sendable {
        var running: [ToolPart] = []
        var completed: [ToolPart] = []
    }

    package init() {}
    private let state = Mutex(State())

    /// A tool call started: remember it as running (result pending).
    /// - Input: имя инструмента, аргументы, id части.
    /// - Output: нет.
    /// - What: добавляет вызов в список выполняющихся.
    /// - Dependencies: `Mutex`.
    package func appendRunning(name: String, args: String, partID: String) {
        state.withLock { $0.running.append(ToolPart(partID: partID, name: name, args: args, result: nil)) }
    }

    /// A tool finished: fold the result into the oldest running call with the
    /// same tool name. If no running call matches (e.g. a result arrived for
    /// a call emitted before this turn), a completed part is appended.
    /// - Input: имя инструмента и его результат.
    /// - Output: нет.
    /// - What: поиск и перенос вызова выполняются в одном `withLock`.
    /// - Dependencies: `Mutex`.
    package func completeLast(name: String, result: String) {
        let fallbackID = UUID().uuidString
        state.withLock { state in
            if let idx = state.running.firstIndex(where: { $0.name == name }) {
                let call = state.running.remove(at: idx)
                state.completed.append(ToolPart(partID: call.partID, name: call.name, args: call.args, result: result))
            } else {
                state.completed.append(ToolPart(partID: fallbackID, name: name, args: "", result: result))
            }
        }
    }

    /// Snapshot of the parts: completed calls first (in order), then running
    /// calls (result == nil → the inspector shows the running state).
    package var parts: [MessagePartContent] {
        let snapshot = state.withLock { $0.completed + $0.running }
        return snapshot.map { .toolCall(name: $0.name, args: $0.args, result: $0.result, callID: $0.partID) }
    }
}
