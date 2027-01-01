import Darwin
import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Two actual DirectTurnService turns, the production executor, explicit
/// synthetic picker, SQLite owner binding, and encoded mock model requests.
/// No window, URLSession, provider settings, browser or ambient home.
@MainActor
@Suite("Owned projectless first write and subsequent actual direct read", .serialized)
struct ProjectlessHandoffDirectWireTests {
    private static let content = "<html>HANDOFF_OWNED_FILE_927</html>"
    private static let secondBody = "SECOND_READ_CONFIRMED_927"
    private static let standalone = ChatSession.standaloneProjectKey

    private actor Wire: DirectChatTransport {
        private(set) var requests: [Data] = []
        private let replies: [Data]
        init(replies: [Data]) { self.replies = replies }
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            guard url == "https://handoff-wire.invalid/v1/chat/completions",
                  headers["Authorization"] == nil, requests.count < replies.count else { return nil }
            requests.append(body)
            return (200, replies[requests.count - 1])
        }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
    }

    private struct Physical: ChatTransport {
        let wire: Wire
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            let result = try await DirectChatClient.send(baseURL: "https://handoff-wire.invalid/v1", apiKey: nil,
                model: request.model, messages: request.messages, parameters: request.parameters, tools: request.tools,
                transport: wire, quotaGate: nil, quotaProviders: [], diagnostics: .init(isEnabled: { false }, log: { _ in }))
            let events: [TransportEvent] = [.requestStarted, .text(result.content)] + result.toolCalls.map(TransportEvent.toolCall)
                + [.finish(reason: result.finishReason)]
            return AsyncThrowingStream { continuation in
                for event in events { continuation.yield(event) }
                continuation.finish()
            }
        }
    }

    private final class Presenter: TurnApprovalPresenter {
        let assistantID: String
        var calls: [PendingToolApproval] = []
        init(_ assistantID: String) { self.assistantID = assistantID }
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            #expect(assistantID == self.assistantID)
            calls += approvals
        }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool {
            assistantID == self.assistantID && approval.tool == "write_file" && approval.accessGrant == nil
                && !approval.isDestructive && approval.message.contains("first.html") && calls.contains(approval)
        }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    @MainActor private struct Fixture {
        let base: URL
        let home: URL
        let project: URL
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let a = UUID().uuidString
        let b = UUID().uuidString
        let phases = TurnPhaseCenter()
        let store: MessageStore
        init() throws {
            try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
            let log = try #require(AppLog.scopedTestLogDestination)
            let scratchPath = log.deletingLastPathComponent().deletingLastPathComponent().path
            let scratch = URL(fileURLWithPath: try Self.physicalPrivateDirectory(scratchPath), isDirectory: true)
            base = scratch.appendingPathComponent("owned-projectless-" + UUID().uuidString, isDirectory: true)
            home = base.appendingPathComponent("synthetic-home", isDirectory: true)
            project = base.appendingPathComponent("selected", isDirectory: true)
            for path in [base, home, project] {
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700])
                _ = try Self.physicalPrivateDirectory(path.path)
            }
            db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
            store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true))
            for id in [a, b] {
                try db.insertSession(id: id, projectId: standalone, title: "Synthetic " + id, directory: standalone,
                    modelId: "fixture", providerId: "synthetic")
            }
            store.currentSessionID = a
            try #require(bridge.saveMessageReportingFailure(.init(role: .user, content: "FOREIGN_CHAT_927", isFinished: true),
                                                            sessionId: b))
        }
        /// The OS's /tmp and /var/folders aliases are the only nonphysical
        /// spellings allowed. Never use the user's home or an arbitrary symlink.
        private static func physicalPrivateDirectory(_ path: String) throws -> String {
            let canonical = try physical(path)
            try #require(canonical.hasPrefix("/private/tmp/") || canonical.hasPrefix("/private/var/folders/"))
            var info = stat()
            let statResult: Int32 = canonical.withCString { lstat($0, &info) }
            let exactDirectoryMode: Bool = (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
                && (info.st_mode & 0o777) == 0o700
            let effectiveUID = geteuid()
            let exactOwner: Bool = info.st_uid == effectiveUID && getuid() == effectiveUID && effectiveUID != 0
            try #require(statResult == 0)
            try #require(exactDirectoryMode)
            try #require(exactOwner)
            return canonical
        }
        static func physical(_ path: String) throws -> String {
            let lexical = path.hasSuffix("/") ? String(path.dropLast()) : path
            let declared = lexical.hasPrefix("/tmp/") || lexical.hasPrefix("/var/folders/")
                ? "/private" + lexical : lexical
            let pointer = try #require(path.withCString { realpath($0, nil) })
            defer { free(pointer) }
            let actual = String(cString: pointer)
            try #require(actual.utf8.elementsEqual(declared.utf8))
            return actual
        }
        func cleanup() {
            db.disconnectForReset()
            do { try FileManager.default.removeItem(at: base) }
            catch { Issue.record("Owned projectless fixture cleanup failed: \(error)") }
        }
        func begin(_ prompt: String, assistantID: String) -> TurnPhaseCenter.Turn {
            store.append(.init(role: .user, content: prompt, isFinished: true), to: a)
            let turn = phases.begin(sessionID: a, assistantID: assistantID)
            store.append(.init(id: assistantID, role: .assistant, content: "", isStreaming: true), to: a)
            return turn
        }
        func messages(excluding assistantID: String) throws -> [DirectChatMessage] {
            try db.getMessagesBySession(sessionId: a).filter { $0.id != assistantID }
                .map { .init(role: $0.role, content: $0.content) }
        }
        func finish(_ turn: TurnPhaseCenter.Turn, body: String) -> Bool {
            store.deliverTerminalAssistantReply(for: turn, phases: phases, finish: { phases.move(to: .finished, for: $0) },
                fill: { $0.content = body })
        }
    }

    @Test("Actual Direct model writes once through an explicit selection; the next owner-bound model request reads the same physical file")
    func sameChatSecondRead() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let firstAssistant = UUID().uuidString
        let firstTurn = f.begin("Create first.html in a new project.", assistantID: firstAssistant)
        let handoff = try ProjectlessFirstWriteHandoff(bridge: f.bridge, sessionID: f.a, directory: Self.standalone)
        let provider = Wire(replies: [
            try toolReply(name: "write_file", args: ["path": "first.html", "content": Self.content], id: "write-927"),
            try textReply("FIRST_WRITE_CONFIRMED_927"),
            try toolReply(name: "read_file", args: ["path": "first.html"], id: "read-927"),
            try textReply(Self.secondBody)
        ])
        let homeFile = f.home.appendingPathComponent("first.html")
        try Data("HOME_CONTROL_927".utf8).write(to: homeFile)
        var picks: [String] = []
        var executor = ProjectWebToolExecutor(projectRoot: f.home.path, sessionId: f.a, messageId: firstAssistant,
            accessLevel: .askBeforeChanges, isProjectless: true, homeDirectory: f.home, services: ToolRuntimeServices())
        executor.projectlessWritePrompt = { name in
            picks.append(name)
            return handoff.select(f.project)
        }
        executor.projectlessWriteSelectionCurrent = {
            f.phases.isActive(firstTurn) && handoff.permits($0)
        }
        executor.projectlessFirstWriteCompleted = { handoff.recordFirstWrite($0) }
        let presenter = Presenter(firstAssistant)
        let first = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(), presenter: presenter,
            assistantID: firstAssistant, sessionID: f.a, projectRoot: f.home.path, agentMode: .build,
            accessLevel: { .askBeforeChanges }, phases: f.phases, turn: firstTurn)
        let before = try f.messages(excluding: firstAssistant)
        let phases = f.phases
        let wrote = try await DirectTurnService.run(messages: before, model: "fixture",
            nativeTools: [WebToolNativeSchema.schema(for: .writeFile)], transport: Physical(wire: provider), tools: first,
            sessionID: f.a, phases: f.phases, turn: firstTurn) { event in
                await MainActor.run { if case .finished = event { return }; _ = phases.receive(event, for: firstTurn) }
            }
        try #require(wrote == .finalAnswer && picks == ["first"])
        try #require(presenter.calls.count == 1 && presenter.calls.first?.tool == "write_file")
        let path = try #require(handoff.path)
        let target = f.project.appendingPathComponent("first.html")
        let written = try #require(handoff.firstWrittenFile)
        try #require(try Fixture.physical(written.path) == Fixture.physical(target.path))
        #expect(try String(contentsOf: target, encoding: .utf8) == Self.content)
        #expect(try String(contentsOf: homeFile, encoding: .utf8) == "HOME_CONTROL_927")
        #expect(try f.db.getSessionDirectory(sessionId: f.a) == Self.standalone)
        try #require(f.finish(firstTurn, body: "FIRST_WRITE_CONFIRMED_927"))
        try #require(f.phases.phase(for: f.a) == .finished && f.phases.turn(for: f.a) == firstTurn)
        try #require(try handoff.commit(bridge: f.bridge, sessionID: f.a, root: path, projectName: "Synthetic")
            == .registeredAndBound)
        #expect(try handoff.commit(bridge: f.bridge, sessionID: f.a, root: path, projectName: "Synthetic") == nil)
        let persistedRoot = try #require(try f.db.getSessionDirectory(sessionId: f.a))
        #expect(persistedRoot.utf8.elementsEqual(path.utf8))
        let generation = try #require(f.db.startupReadReceipt)
        let scope = try f.db.readOrdinaryHistoryScope(sessionID: f.a, expectedDirectory: persistedRoot, expectedGeneration: generation)
        #expect(scope.owner.storedProjectID.utf8.elementsEqual(path.utf8))
        #expect(try f.db.getSessionDirectory(sessionId: f.b) == Self.standalone)
        let saved = try f.db.getSessionsByProject(projectId: path)
        try #require(saved.count == 1 && saved.first?.id == f.a && saved.first?.modelId == "fixture"
            && saved.first?.providerId == "synthetic")
        let secondAssistant = UUID().uuidString
        let secondTurn = f.begin("Read first.html now.", assistantID: secondAssistant)
        let secondExecutor = ProjectWebToolExecutor(projectRoot: scope.owner.storedDirectory, sessionId: f.a,
            messageId: secondAssistant, accessLevel: .askBeforeChanges, isProjectless: false, homeDirectory: f.home,
            services: ToolRuntimeServices())
        let secondPresenter = Presenter(secondAssistant)
        let second = LocalTurnToolRuntime(executor: secondExecutor, state: DirectTurnEngineState(),
            presenter: secondPresenter, assistantID: secondAssistant, sessionID: f.a, projectRoot: persistedRoot,
            agentMode: .build, accessLevel: { .askBeforeChanges }, phases: f.phases, turn: secondTurn)
        let read = try await DirectTurnService.run(messages: f.messages(excluding: secondAssistant), model: "fixture",
            nativeTools: [WebToolNativeSchema.schema(for: .readFile)], transport: Physical(wire: provider), tools: second,
            sessionID: f.a, phases: f.phases, turn: secondTurn) { event in
                await MainActor.run { if case .finished = event { return }; _ = phases.receive(event, for: secondTurn) }
            }
        try #require(read == .finalAnswer && secondPresenter.calls.isEmpty)
        try #require(f.finish(secondTurn, body: Self.secondBody))
        let posts = await provider.requests
        try #require(posts.count == 4)
        let rows = try posts.map { data -> [[String: JSONValue]] in
            let body = try #require(try JSONValue.decode(data).objectValue)
            return try #require(body["messages"]?.arrayValue).compactMap(\.objectValue)
        }
        #expect(rows[1].last?["role"]?.stringValue == "tool")
        #expect(rows[1].last?["content"]?.stringValue?.contains("ok: wrote") == true)
        let priorContents: [String] = rows[2].compactMap { $0["content"]?.stringValue }
        #expect(priorContents.contains("FIRST_WRITE_CONFIRMED_927"))
        #expect(rows[3].last?["role"]?.stringValue == "tool")
        #expect(rows[3].last?["content"]?.stringValue?.contains(Self.content) == true)
        #expect(posts.allSatisfy { !String(decoding: $0, as: UTF8.self).contains("FOREIGN_CHAT_927") })
        #expect(!(rows[3].last?["content"]?.stringValue?.contains("HOME_CONTROL_927") ?? true))
        let history = try f.db.getMessagesBySession(sessionId: f.a)
        #expect(history.map(\.role) == ["user", "assistant", "user", "assistant"])
        #expect(history.last?.content == Self.secondBody && history.last?.isFinished == true)
    }

    @Test("Exact same-ID standalone recreation retires the original write receipt and cannot bind the replacement")
    func replacedOwnerCannotBind() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let handoff = try ProjectlessFirstWriteHandoff(bridge: f.bridge, sessionID: f.a, directory: Self.standalone)
        let path = try await writePrivateFixture(f, handoff: handoff)
        try #require(try f.db.deleteSession(id: f.a))
        try f.db.insertSession(id: f.a, projectId: Self.standalone, title: "Replacement", directory: Self.standalone)
        #expect(try f.db.bindOwnedProjectlessSessionToProject(handoff.owner, projectPath: path,
            projectName: "Synthetic") == nil)
        #expect(!handoff.permits(path))
        #expect(try handoff.commit(bridge: f.bridge, sessionID: f.a, root: path, projectName: "Synthetic") == nil)
        #expect(try f.db.getSessionDirectory(sessionId: f.a) == Self.standalone)
        #expect(try f.db.getSessionsByProject(projectId: path).isEmpty)
    }

    @Test("Owner mutation during destination registration rolls the whole same-transaction binding back")
    func triggerRetiresRegistration() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let connection = try #require(f.db.db)
        try connection.run("""
            CREATE TRIGGER fixture_retire_projectless AFTER INSERT ON projects BEGIN
              UPDATE sessions SET directory='changed' WHERE id='\(f.a)';
            END
            """)
        let handoff = try ProjectlessFirstWriteHandoff(bridge: f.bridge, sessionID: f.a, directory: Self.standalone)
        let path = try await writePrivateFixture(f, handoff: handoff)
        #expect(throws: (any Error).self) {
            try handoff.commit(bridge: f.bridge, sessionID: f.a, root: path, projectName: "Synthetic")
        }
        #expect(try f.db.getSessionDirectory(sessionId: f.a) == Self.standalone)
        #expect(try connection.scalar("SELECT count(*) FROM projects WHERE id=?", path) as? Int64 == 0)
    }

    @Test("Explicit standalone first write and authorized bound edit/append preserve exact 601→602→603 physical lines")
    func explicitStandalonePhysicalMutations() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let name = "standalone.html"
        let initial = Self.standaloneHTML()
        let target = f.project.appendingPathComponent(name)
        let control = f.home.appendingPathComponent(name)
        try Data("HOME_STANDALONE_CONTROL".utf8).write(to: control)
        let request = "Create a standalone HTML file. Keep the entire result in one file."
        var executor = ProjectWebToolExecutor(projectRoot: f.home.path, sessionId: f.a,
            accessLevel: .askBeforeChanges, isProjectless: true, homeDirectory: f.home,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: f.home)))
        executor.singleFileDeliverable = FileLengthGuardLogic.requestsSingleFile(request)
        try #require(executor.singleFileDeliverable)
        let write = WebToolCall(name: "write_file", arguments: ["path": name, "content": initial])
        let unselected = await executor.execute(write, userApproved: true)
        #expect(unselected.contains("project_required"))
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(try Data(contentsOf: control) == Data("HOME_STANDALONE_CONTROL".utf8))
        let handoff = try ProjectlessFirstWriteHandoff(bridge: f.bridge, sessionID: f.a, directory: Self.standalone)
        var prompts: [String] = []
        executor.projectlessWritePrompt = { name in
            prompts.append(name)
            return handoff.select(f.project)
        }
        executor.projectlessWriteSelectionCurrent = { handoff.permits($0) }
        executor.projectlessFirstWriteCompleted = { handoff.recordFirstWrite($0) }
        let waiting = await executor.execute(write)
        #expect(waiting.contains("requires approval"))
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(handoff.firstWrittenFile == nil)
        let written = await executor.execute(write, userApproved: true)
        try #require(written.hasPrefix("ok: wrote"))
        let receipt = try #require(handoff.firstWrittenFile)
        #expect(try Fixture.physical(receipt.path) == Fixture.physical(target.path))
        #expect(prompts == ["standalone", "standalone"])
        try Self.requireExactBytes(target, initial, lines: 601)
        let selected = try #require(handoff.path)
        try #require(try handoff.commit(bridge: f.bridge, sessionID: f.a, root: selected,
            projectName: "Synthetic standalone") == .registeredAndBound)
        let boundRoot = try #require(try f.db.getSessionDirectory(sessionId: f.a))
        #expect(boundRoot.utf8.elementsEqual(selected.utf8))
        #expect(try f.db.getSessionDirectory(sessionId: f.b) == Self.standalone)
        var bound = ProjectWebToolExecutor(projectRoot: boundRoot, sessionId: f.a,
            accessLevel: .askBeforeChanges, homeDirectory: f.home,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: f.home)))
        bound.singleFileDeliverable = FileLengthGuardLogic.requestsSingleFile("Update the standalone HTML file without splitting it.")
        try #require(bound.singleFileDeliverable)
        try await Self.mutateLargeStandalone(bound, target: target, initial: initial)
        #expect(try Data(contentsOf: control) == Data("HOME_STANDALONE_CONTROL".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: selected) == [name])
    }

    @Test("Ordinary project keeps the 600-line budget for write, edit and append even with Full access")
    func ordinaryProjectPhysicalBudget() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let name = "module.html"
        let target = f.project.appendingPathComponent(name)
        let oversized = Self.standaloneHTML()
        let baseline = oversized.replacingOccurrences(of: "<p>row-595 — данные</p>\n", with: "")
        var executor = ProjectWebToolExecutor(projectRoot: f.project.path, accessLevel: .fullAccess,
            homeDirectory: f.home,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: f.home)))
        executor.singleFileDeliverable = FileLengthGuardLogic.requestsSingleFile("Implement separate modules in this project.")
        try #require(!executor.singleFileDeliverable)
        let blockedWrite = await executor.execute(.init(name: "write_file", arguments: ["path": name, "content": oversized]))
        #expect(blockedWrite.hasPrefix("error:") && blockedWrite.contains("601 lines"))
        #expect(!FileManager.default.fileExists(atPath: target.path))
        let allowedWrite = await executor.execute(.init(name: "write_file", arguments: ["path": name, "content": baseline]))
        try #require(allowedWrite.hasPrefix("ok: wrote"))
        try Self.requireExactBytes(target, baseline, lines: 600)
        let replacement = "<!-- EDITED_HEADER -->\n<!-- EXTRA_HEADER -->"
        let blockedEdit = await executor.execute(.init(name: "edit_file", arguments: ["path": name,
            "old": "<!-- ORIGINAL_HEADER -->", "new": replacement]), userApproved: true)
        #expect(blockedEdit.hasPrefix("error:") && blockedEdit.contains("601 lines"))
        try Self.requireExactBytes(target, baseline, lines: 600)
        let blockedAppend = await executor.execute(.init(name: "append_file", arguments: ["path": name,
            "content": "<!-- APPENDED -->\n"]), userApproved: true)
        #expect(blockedAppend.hasPrefix("error:") && blockedAppend.contains("601 lines"))
        try Self.requireExactBytes(target, baseline, lines: 600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.project.path) == [name])
    }

    private static func mutateLargeStandalone(_ executor: ProjectWebToolExecutor, target: URL, initial: String) async throws {
        let name = target.lastPathComponent
        let replacement = "<!-- EDITED_HEADER -->\n<!-- EXTRA_HEADER -->"
        let edit = WebToolCall(name: "edit_file", arguments: ["path": name,
            "old": "<!-- ORIGINAL_HEADER -->", "new": replacement])
        let noEdit = await executor.execute(edit)
        #expect(noEdit.contains("requires approval"))
        try requireExactBytes(target, initial, lines: 601)
        let edited = await executor.execute(edit, userApproved: true)
        try #require(edited.hasPrefix("ok: edited"))
        let expectedEdit = initial.replacingOccurrences(of: "<!-- ORIGINAL_HEADER -->", with: replacement)
        try requireExactBytes(target, expectedEdit, lines: 602)
        let additional = "<!-- APPENDED -->\n"
        let append = WebToolCall(name: "append_file", arguments: ["path": name, "content": additional])
        let noAppend = await executor.execute(append)
        #expect(noAppend.contains("requires approval"))
        try requireExactBytes(target, expectedEdit, lines: 602)
        let appended = await executor.execute(append, userApproved: true)
        try #require(appended.hasPrefix("ok: wrote"))
        try requireExactBytes(target, expectedEdit + additional, lines: 603)
    }

    private static func standaloneHTML() -> String {
        let rows = (1...595).map { "<p>row-\($0) — данные</p>\n" }.joined()
        return "<!doctype html>\n<html>\n<body>\n<!-- ORIGINAL_HEADER -->\n" + rows + "</body>\n</html>\n"
    }

    private static func requireExactBytes(_ target: URL, _ expected: String, lines: Int) throws {
        let actual = try Data(contentsOf: target)
        #expect(actual == Data(expected.utf8))
        let newlineCount = actual.filter { $0 == 10 }.count
        #expect(newlineCount == lines)
    }

    private func writePrivateFixture(_ f: Fixture, handoff: ProjectlessFirstWriteHandoff) async throws -> String {
        var executor = ProjectWebToolExecutor(projectRoot: f.home.path, sessionId: f.a, accessLevel: .askBeforeChanges,
            isProjectless: true, projectlessWritePrompt: { _ in handoff.select(f.project) },
            homeDirectory: f.home, services: ToolRuntimeServices())
        executor.projectlessWriteSelectionCurrent = { handoff.permits($0) }
        executor.projectlessFirstWriteCompleted = { handoff.recordFirstWrite($0) }
        let path = try #require(handoff.select(f.project))
        #expect(try handoff.commit(bridge: f.bridge, sessionID: f.a, root: path, projectName: "Synthetic") == nil)
        let output = await executor.execute(WebToolCall(name: "write_file",
            arguments: ["path": "first.html", "content": Self.content]), userApproved: true)
        try #require(output.hasPrefix("ok: wrote") && handoff.firstWrittenFile != nil)
        return path
    }

    private func toolReply(name: String, args: [String: String], id: String) throws -> Data {
        let arguments = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        return try JSONSerialization.data(withJSONObject: ["choices": [["message": ["role": "assistant",
            "content": "", "tool_calls": [["id": id, "type": "function",
                "function": ["name": name, "arguments": arguments]]]], "finish_reason": "tool_calls"]]])
    }

    private func textReply(_ text: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["choices": [["message": ["role": "assistant", "content": text],
            "finish_reason": "stop"]]])
    }
}
