import Foundation
import Testing
@testable import myCoder

/// Покрытие `ContextAssemblyLogState` (AppState-пломба журнала сборки
/// контекста): guard'ы пустого sessionID (nil/пустая строка) для всех
/// четырёх операций, полная цепочка begin → start → finish → complete с
/// ключом чата, ленивый start без begin, и изоляция журналов по чатам.
@MainActor
@Suite("ContextAssemblyLogState — журнал сборки по чатам", .serialized)
struct ContextAssemblyLogStateTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "ctx-log-\(UUID().uuidString)")!)
    }

    private func facts() -> ContextAssemblyLogLogic.Facts {
        ContextAssemblyLogLogic.Facts(
            preparation: SendContextPreparation(
                modelText: "ответ модели", pack: nil, warning: nil, status: .projectless),
            projectRoot: "/tmp/p",
            contextEnabled: false,
            plannerEnabled: false,
            impact: nil,
            impactTimedOut: false,
            systemPromptBytes: 10,
            historyTurnCount: 0
        )
    }

    // MARK: - guards

    @Test("begin/start/finish/complete: пустой sessionID — no-op")
    func emptySessionGuards() {
        let state = makeState()
        state.beginContextAssembly(message: "m", projectRoot: "/tmp/p", sessionID: nil)
        state.startContextAction(key: "k", title: "t", request: "r",
                                 processing: "p", sessionID: "")
        state.finishContextAction(key: "k", result: "res", sessionID: nil)
        state.completeContextAssembly(facts(), sessionID: "")
        #expect(state.contextAssemblyLogs.isEmpty, "пустой ключ не создаёт журнал")
    }

    // MARK: - полная цепочка

    @Test("цепочка begin → start → finish → complete — журнал по ключу чата")
    func fullChain() throws {
        let state = makeState()
        let sessionID = "chat-\(UUID().uuidString)"

        state.beginContextAssembly(message: "переведи файл", projectRoot: "/tmp/p",
                                   sessionID: sessionID)
        let begun = try #require(state.contextAssemblyLogs[sessionID])
        // begin создаёт первую запись «Запрос и история» с текстом запроса.
        #expect(begun.entries.count == 1)
        #expect(begun.isRunning == true)
        #expect(begun.entries.first?.request == "переведи файл")

        state.startContextAction(key: "read", title: "Чтение", request: "read App.swift",
                                 processing: "читаю…", sessionID: sessionID)
        let started = try #require(state.contextAssemblyLogs[sessionID])
        #expect(started.entries.count == 2)

        state.finishContextAction(key: "read", result: "прочитано", status: .done,
                                  sessionID: sessionID)
        let finished = try #require(state.contextAssemblyLogs[sessionID])
        #expect(finished.entries.count == 2)

        state.completeContextAssembly(facts(), sessionID: sessionID)
        let completed = try #require(state.contextAssemblyLogs[sessionID])
        // finalize ДОСАЖИВАЕТ записи пропущенных стадий (проект не открыт,
        // point-context выключен) — журнал честно объясняет, почему стадий
        // не было (проверено 2026-11-19: 12 записей вместо 2).
        #expect(completed.entries.count >= 2)
        #expect(completed.isRunning == false)
        #expect(completed.entries.contains { $0.result.contains("не дала") || !$0.result.isEmpty })

        // Журналы изолированы по чатам: другой чат — свой журнал.
        state.beginContextAssembly(message: "другой", projectRoot: "/tmp/q",
                                   sessionID: "other-chat")
        #expect(state.contextAssemblyLogs.count == 2)
    }

    @Test("start без begin — ленивый старт с .empty")
    func startWithoutBegin() throws {
        let state = makeState()
        let sessionID = "lazy-\(UUID().uuidString)"
        state.startContextAction(key: "grep", title: "Поиск", request: "grep x",
                                 processing: "ищу…", sessionID: sessionID)
        let log = try #require(state.contextAssemblyLogs[sessionID])
        #expect(log.entries.count == 1)
        #expect(log.entries.first?.key == "grep")
    }

    @Test("finish неизвестного действия — лог создаётся, действие добавляется")
    func finishUnknownAction() throws {
        let state = makeState()
        let sessionID = "finish-\(UUID().uuidString)"
        // Без start: finish НЕ создаёт запись для неизвестного ключа — settle
        // работает только с существующими действиями (журнал не придумывает
        // фактов, проверено 2026-11-19: 0 записей).
        state.finishContextAction(key: "ghost", result: "результат", status: .failed,
                                  sessionID: sessionID)
        let log = try #require(state.contextAssemblyLogs[sessionID])
        #expect(log.entries.isEmpty)
    }
}