import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 3.1: решение и исполнение вызовов хода живут в Services; вью
/// только показывает карточки (`TurnApprovalPresenter`). Проверяем без
/// SwiftUI: карточка и вердикт, отказ без исполнения, plan-режим без
/// карточки, кэш повтора и независимость двух одновременных ходов.
@MainActor
@Suite("Инструменты хода без вью (3.1)")
struct LocalTurnToolRuntimeTests {
    /// Подставной показ: запоминает карточки и отвечает заданным вердиктом.
    @MainActor
    private final class FakePresenter: TurnApprovalPresenter {
        var verdict: Bool
        private(set) var shown: [PendingToolApproval] = []
        init(verdict: Bool) { self.verdict = verdict }
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            shown.append(contentsOf: approvals)
        }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { verdict }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("turn-tools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func runtime(root: URL, presenter: FakePresenter, mode: AgentMode = .build,
                         state: DirectTurnEngineState? = nil) -> LocalTurnToolRuntime {
        LocalTurnToolRuntime(
            executor: ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .askBeforeChanges),
            state: state ?? DirectTurnEngineState(), presenter: presenter, assistantID: "a1", sessionID: nil,
            projectRoot: root.path, agentMode: mode, accessLevel: { .askBeforeChanges },
            phases: TurnPhaseCenter())
    }

    private func write(_ name: String) -> WebToolCall {
        WebToolCall(name: "write_file", arguments: ["path": name, "content": "x"])
    }

    @Test("Запись спрашивает карточку; одобрение пускает исполнение")
    func approvedWriteRuns() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let presenter = FakePresenter(verdict: true)
        let tools = runtime(root: root, presenter: presenter)
        let call = write("a.txt")
        #expect(await tools.approve(call, afterExternalRead: false) == .allow)
        #expect(presenter.shown.map(\.tool) == ["write_file"])
        _ = await tools.execute(call)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("a.txt").path))
    }

    @Test("Отказ на карточке: причина уходит модели, файл не создаётся")
    func deniedWriteDoesNotRun() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let tools = runtime(root: root, presenter: FakePresenter(verdict: false))
        let verdict = await tools.approve(write("b.txt"), afterExternalRead: false)
        #expect(verdict == .deny(reason: "user denied permission: write_file was not executed."))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("b.txt").path))
    }

    @Test("Режим plan отказывает в записи без карточки")
    func planModeRefusesWithoutCard() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let presenter = FakePresenter(verdict: true)
        let tools = runtime(root: root, presenter: presenter, mode: .plan)
        guard case .deny = await tools.approve(write("c.txt"), afterExternalRead: false) else {
            Issue.record("plan пропустил запись")
            return
        }
        #expect(presenter.shown.isEmpty)
    }

    @Test("Повтор того же чтения в ходе берётся из кэша")
    func identicalReadIsCached() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try "hello".write(to: root.appendingPathComponent("r.txt"), atomically: true, encoding: .utf8)
        let tools = runtime(root: root, presenter: FakePresenter(verdict: true))
        let read = WebToolCall(name: "read_file", arguments: ["path": "r.txt"])
        let first = await tools.execute(read)
        let second = await tools.execute(read)
        #expect(!first.contains("cached result"))
        #expect(second.contains("cached result returned"))
    }

    @Test("Два хода: одобрение одного не пускает тот же вызов другого")
    func twoTurnsAreIndependent() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let approving = runtime(root: root, presenter: FakePresenter(verdict: true))
        let refusing = runtime(root: root, presenter: FakePresenter(verdict: false))
        #expect(await approving.approve(write("same.txt"), afterExternalRead: false) == .allow)
        #expect(await refusing.approve(write("same.txt"), afterExternalRead: false) != .allow)
        #expect(approving.state.approvedCalls.count == 1)
        #expect(refusing.state.approvedCalls.isEmpty)
    }
}
