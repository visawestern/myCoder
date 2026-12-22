import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 3.1: адаптеры прямого хода живут в Services и
/// проверяются без SwiftUI.
@MainActor
@Suite("Адаптеры прямого хода (книга 3.1)")
struct ChatTurnAdaptersTests {

    private actor Recorder {
        private(set) var values: [(String, Bool)] = []
        func add(_ value: (String, Bool)) { values.append(value) }
    }

    @Test("Отпечаток вызова не зависит от порядка аргументов")
    func fingerprintIsOrderIndependent() {
        let a = WebToolCall(name: "write_file", arguments: ["path": "a", "content": "x"])
        let b = WebToolCall(name: "write_file", arguments: ["content": "x", "path": "a"])
        #expect(DirectTurnEngineState.fingerprint(a) == DirectTurnEngineState.fingerprint(b))
        #expect(DirectTurnEngineState.fingerprint(a) != DirectTurnEngineState.fingerprint(
            WebToolCall(name: "edit_file", arguments: ["path": "a", "content": "x"])))
    }

    @Test("Отпечаток не склеивает разные наборы аргументов (нет коллизии)")
    func fingerprintHasNoCollision() {
        // Склейка "k=v&…" давала одинаковый отпечаток этим двум вызовам, и
        // одобренный вызов снимал бы гейт с другого.
        let first = WebToolCall(name: "write_file", arguments: ["content": "c&path=p"])
        let second = WebToolCall(name: "write_file", arguments: ["content": "c", "path": "p"])
        #expect(DirectTurnEngineState.fingerprint(first) != DirectTurnEngineState.fingerprint(second))
    }

    @Test("Гейт передаёт признак внешнего чтения в решение")
    func gatePassesAfterExternalRead() async {
        let recorder = Recorder()
        let gate = ChatTurnApprovalGate { call, afterExternalRead in
            await recorder.add((call.name, afterExternalRead))
            return .allow
        }
        _ = await gate.approve(tool: "read_file", arguments: [:])
        _ = await gate.approveAfterExternalRead(tool: "write_file", arguments: [:], source: "web_fetch")
        let values = await recorder.values
        #expect(values.map(\.0) == ["read_file", "write_file"])
        #expect(values.map(\.1) == [false, true])
    }

    @Test("Исполнитель проксирует замыкание")
    func executorProxies() async {
        let executor = ChatTurnToolExecutor { call in "ok: \(call.name)" }
        let result = await executor.execute(WebToolCall(name: "list_dir", arguments: [:]))
        #expect(result == "ok: list_dir")
    }

    @Test("Checked adapters preserve main-actor ownership and external approval from a detached task")
    func adaptersCrossIsolation() async {
        let owner = Owner()
        let executor = ChatTurnToolExecutor { call in await owner.run(call) }
        let gate = ChatTurnApprovalGate { call, afterExternalRead in
            await owner.approve(call, afterExternalRead: afterExternalRead)
        }
        let send: @Sendable () async -> (TurnApprovalVerdict, String) = {
            let call = WebToolCall(name: "write_file", arguments: ["path": "synthetic"])
            let verdict = await gate.approveAfterExternalRead(call, source: "fixture")
            let result = await executor.execute(WebToolCall(name: "read_file", arguments: ["path": "synthetic"]))
            return (verdict, result)
        }
        let (verdict, result) = await Task.detached(operation: send).value
        #expect(verdict == .deny(reason: "fixture denied"))
        #expect(result == "fixture result")
        #expect(owner.trace == ["approval:write_file:true", "execute:read_file"])
    }

    @MainActor
    private final class Owner {
        private(set) var trace: [String] = []
        func run(_ call: WebToolCall) -> String {
            trace.append("execute:\(call.name)")
            return "fixture result"
        }
        func approve(_ call: WebToolCall, afterExternalRead: Bool) -> TurnApprovalVerdict {
            trace.append("approval:\(call.name):\(afterExternalRead)")
            return .deny(reason: "fixture denied")
        }
    }
}
