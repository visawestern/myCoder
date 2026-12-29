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
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return url
    }

    private func runtime(root: URL, presenter: FakePresenter, mode: AgentMode = .build,
                         state: DirectTurnEngineState? = nil,
                         access: AccessLevel = .askBeforeChanges) -> LocalTurnToolRuntime {
        LocalTurnToolRuntime(
            executor: ProjectWebToolExecutor(projectRoot: root.path, accessLevel: access, homeDirectory: root,
                services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root))),
            state: state ?? DirectTurnEngineState(), presenter: presenter, assistantID: "a1", sessionID: nil,
            projectRoot: root.path, agentMode: mode, accessLevel: { access },
            phases: TurnPhaseCenter())
    }

    private static let quoteFeedback = "The supplied path value contains literal surrounding quotes. If they were only syntax, remove them from the value; keep them if part of the intended filename. No alternate path was attempted."

    private func quotedFailure(_ path: String) -> String {
        "error: cannot list \(path)\n" + Self.quoteFeedback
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


    @Test("Two typed absolute-shaped quoted directory failures precede block; successful and literal reads remain ordinary")
    func literalQuotedDirectoryRepeat() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) } // best-effort: synthetic fixture cleanup
        try FileManager.default.createDirectory(at: root.appendingPathComponent(#""real""#), withIntermediateDirectories: true)
        let tools = runtime(root: root, presenter: FakePresenter(verdict: true))
        let path = "\"" + root.appendingPathComponent("missing").path + "\""
        let a = WebToolCall(name: "list_dir", arguments: ["path": path])
        let b = WebToolCall(name: "list_dir", arguments: ["path": "."])
        #expect(await tools.approve(a, afterExternalRead: false) == .allow)
        let first = await tools.executeOutcome(a)
        #expect(!first.repeatBlocked && first.text == quotedFailure(path))
        #expect(await tools.approve(b, afterExternalRead: false) == .allow)
        let progress = await tools.executeOutcome(b)
        #expect(!progress.repeatBlocked)
        #expect(await tools.approve(a, afterExternalRead: false) == .allow)
        let afterProgress = await tools.executeOutcome(a)
        #expect(await tools.approve(a, afterExternalRead: false) == .allow)
        let second = await tools.executeOutcome(a)
        #expect(!afterProgress.repeatBlocked && !second.repeatBlocked)
        #expect(afterProgress.text == first.text && second.text == first.text)
        #expect(await tools.approve(a, afterExternalRead: false) == .allow)
        let blocked = await tools.executeOutcome(a)
        #expect(blocked.repeatBlocked)
        for _ in 0..<3 {
            let call = WebToolCall(name: "list_dir", arguments: ["path": #""real""#])
            #expect(await tools.approve(call, afterExternalRead: false) == .allow)
            let literal = await tools.executeOutcome(call)
            #expect(!literal.repeatBlocked && !literal.text.contains(Self.quoteFeedback))
        }
        let relativeMissing = WebToolCall(name: "list_dir", arguments: ["path": #""missing""#])
        for _ in 0..<3 {
            #expect(await tools.approve(relativeMissing, afterExternalRead: false) == .allow)
            let relative = await tools.executeOutcome(relativeMissing)
            #expect(!relative.repeatBlocked && relative.text == #"error: cannot list "missing""#)
        }
        for _ in 0..<3 {
            #expect(await tools.approve(b, afterExternalRead: false) == .allow)
            let success = await tools.executeOutcome(b)
            #expect(!success.repeatBlocked && success.text.contains("cached result returned"))
        }
    }

    @Test("Actual local runtime preserves the two physical failure threshold across cached directory B")
    func cachedListingDoesNotResetPhysicalFailureStreak() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) } // best-effort: isolated fixture cleanup
        let tools = runtime(root: root, presenter: FakePresenter(verdict: true))
        let path = "\"" + root.appendingPathComponent("missing").path + "\""
        let a = WebToolCall(name: "list_dir", arguments: ["path": path])
        let b = WebToolCall(name: "list_dir", arguments: ["path": "."])
        #expect(await tools.approve(b, afterExternalRead: false) == .allow)
        let warm = await tools.executeOutcome(b)
        #expect(!warm.repeatBlocked && !warm.text.contains("cached result returned"))
        for _ in 0..<2 {
            #expect(await tools.approve(a, afterExternalRead: false) == .allow)
            let failed = await tools.executeOutcome(a)
            #expect(!failed.repeatBlocked && failed.text == quotedFailure(path))
            #expect(await tools.approve(b, afterExternalRead: false) == .allow)
            let cached = await tools.executeOutcome(b)
            #expect(cached.cachedReplay && !cached.repeatBlocked)
            #expect(cached.text == warm.text + "\n[identical call already executed in this turn — cached result returned, tool not re-run]")
        }
        #expect(await tools.approve(a, afterExternalRead: false) == .allow)
        let blocked = await tools.executeOutcome(a)
        #expect(blocked.repeatBlocked)
        // A different, truly executed directory listing is fresh work.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("new"), withIntermediateDirectories: true)
        let new = WebToolCall(name: "list_dir", arguments: ["path": "new"])
        #expect(await tools.approve(new, afterExternalRead: false) == .allow)
        let changed = await tools.executeOutcome(new)
        #expect(!changed.repeatBlocked && !changed.text.contains("cached result returned"))
        #expect(await tools.approve(a, afterExternalRead: false) == .allow)
        let retry = await tools.executeOutcome(a)
        #expect(!retry.repeatBlocked && retry.text == quotedFailure(path))
    }

    @Test("An existing quoted-shaped literal file is not a missing-directory streak")
    func existingLiteralFileDoesNotBlock() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) } // best-effort: isolated fixture cleanup
        let tools = runtime(root: root, presenter: FakePresenter(verdict: true))
        let path = #""/literal-file""#
        let target = tools.executor.url(for: path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not-a-directory".utf8).write(to: target, options: .withoutOverwriting)
        #expect(FileManager.default.fileExists(atPath: target.path))
        #expect(WebToolProtocolEmulator.isPathInsideRoot(path, root: root.path))
        let call = WebToolCall(name: "list_dir", arguments: ["path": path])
        for _ in 0..<3 {
            #expect(await tools.approve(call, afterExternalRead: false) == .allow)
            let result = await tools.executeOutcome(call)
            #expect(!result.repeatBlocked && result.text == quotedFailure(path))
        }
    }

    @Test("Quoted local-looking path escaping through a synthetic symlink is not streak evidence")
    func foreignQuotedListingDoesNotBlock() async throws {
        let namespace = try makeRoot()
        defer { try? FileManager.default.removeItem(at: namespace) } // best-effort: isolated fixture cleanup
        let root = namespace.appendingPathComponent("project", isDirectory: true)
        let foreign = namespace.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("\""), withDestinationURL: foreign)
        let path = #""/missing""#
        #expect(!WebToolProtocolEmulator.isPathInsideRoot(path, root: root.path))
        let tools = runtime(root: root, presenter: FakePresenter(verdict: true), access: .fullAccess)
        let call = WebToolCall(name: "list_dir", arguments: ["path": path])
        for _ in 0..<3 {
            #expect(await tools.approve(call, afterExternalRead: false) == .allow)
            let result = await tools.executeOutcome(call)
            // The existing host hint may accompany this external failure. It is
            // not an observation ticket and cannot turn into a streak.
            #expect(!result.repeatBlocked && result.text.contains(Self.quoteFeedback))
            #expect(!result.text.contains("literal absolute-looking"))
            #expect(result.text.hasPrefix("error"))
        }
        // Corrected out-of-project absolute argument remains subject to existing confirmation.
        let denied = runtime(root: root, presenter: FakePresenter(verdict: false))
        let corrected = WebToolCall(name: "list_dir", arguments: ["path": foreign.path])
        guard case .deny = await denied.approve(corrected, afterExternalRead: false) else {
            Issue.record("outside-root approval gate changed")
            return
        }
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
