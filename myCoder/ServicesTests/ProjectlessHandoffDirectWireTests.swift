import Darwin
import Foundation
import SQLite
import Testing
import MyCoderTestSupport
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
        let delegatesToolDecisions: Bool
        init(_ assistantID: String, delegated: Bool = false) {
            self.assistantID = assistantID
            self.delegatesToolDecisions = delegated
        }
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
        private let fileBacked: Bool
        init(fileBacked: Bool = false) throws {
            self.fileBacked = fileBacked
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
            if fileBacked {
                let program = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: home)
                try FileManager.default.createDirectory(at: program.deletingLastPathComponent(),
                    withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                _ = try Self.physicalPrivateDirectory(program.deletingLastPathComponent().path)
                db = DatabaseManager(preparingAt: program)
                try #require(!db.isInMemory && db.dbPath == program.path)
            } else {
                db = DatabaseManager.createInMemory()
                try #require(db.isInMemory && db.dbPath == ":memory:")
            }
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
            if fileBacked { ProjectDatabaseManager.evictProject(projectPath: project.path, homeDirectory: home) }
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

    @Test("Actual Direct model writes once through an explicit selection; the next owner-bound model request reads the same physical file", arguments: [false, true])
    func sameChatSecondRead(delegated: Bool) async throws {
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
        let presenter = Presenter(firstAssistant, delegated: delegated)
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
        if delegated {
            try #require(presenter.calls.isEmpty)
        } else {
            try #require(presenter.calls.count == 1 && presenter.calls.first?.tool == "write_file")
        }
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


    @Test("Actual Legacy Serve first reply, physical standalone write, exact promotion and next same-session POST")
    func legacyProjectlessSameSessionContinuation() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let prompt = "Create first.html in a new project."
        let assistant = UUID().uuidString
        let phase = f.begin(prompt, assistantID: assistant)
        let generation = try #require(f.db.startupReadReceipt)
        let original = try f.db.readOrdinaryHistoryScope(sessionID: f.a, expectedDirectory: Self.standalone,
            expectedGeneration: generation)
        let owner = try LegacyServeStoredDispatchOwner(bridge: f.bridge, scope: original)
        let ownerCurrent: @MainActor () -> Bool = { owner.current() }
        let authorize: DirectRequestDispatch.Authorization = {
            try Task.checkCancellation()
            guard f.phases.isActive(phase), owner.current() else { throw DirectRouteInvalidated() }
        }
        let bindPending: @MainActor (ProjectlessFirstWriteHandoff, String) -> Bool = {
            owner.bindPendingHandoff($0, root: $1)
        }
        let pendingCurrent: @MainActor (ProjectlessFirstWriteHandoff, String) -> Bool = {
            owner.permitsPendingHandoff($0, root: $1)
        }
        let acceptTransition: @MainActor (ProjectlessFirstWriteHandoff) -> Bool = { owner.adoptCommittedHandoff($0) }
        let currentScope: @MainActor () -> OrdinaryStoredHistoryScope = { owner.scope }

        let host = UUID().uuidString.lowercased() + ".legacy-handoff.invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NonDirectFixtureWire.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); NonDirectFixtureWire.finish(host) }
        let path = "/session/\(f.a)/message"
        let first = Data(#"{"info":{"role":"assistant"},"parts":[{"type":"text","text":"physical write requested"}]}"#.utf8)
        let next = Data(#"{"info":{"role":"assistant"},"parts":[{"type":"text","text":"same physical owner continued"}]}"#.utf8)
        NonDirectFixtureWire.register(host, [path: [first, next]], hold: nil)
        let options = MessageSendOptions(agent: "build", modelID: "fixture", providerID: "synthetic", messageID: "original-human")
        let parameters = ModelCallParameters(maxTokens: 512)
        let turn = SessionModelTurn(sessionID: f.a, options: options,
            client: MimoServeClient(host: host, port: 8765, session: session), parameters: parameters,
            authorizeDispatch: authorize, recordRequestTrace: { _ in })
        let initial = try await turn.start(parts: [.text(prompt)])
        try #require(SessionSendLogic.assistantResponse(from: initial)?.textContent == "physical write requested")
        try #require(NonDirectFixtureWire.receipts(host).count == 1)

        let handoff = try ProjectlessFirstWriteHandoff(bridge: f.bridge, sessionID: f.a, directory: Self.standalone)
        let root = try #require(handoff.select(f.project))
        let controlFile = f.home.appendingPathComponent("first.html")
        try Data("HOME_FIRST_WRITE_CONTROL".utf8).write(to: controlFile)
        var executor = ProjectWebToolExecutor(projectRoot: f.home.path, sessionId: f.a, messageId: assistant,
            accessLevel: .askBeforeChanges, isProjectless: true, homeDirectory: f.home,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: f.home)))
        executor.projectlessWritePrompt = { _ in
            bindPending(handoff, root) ? root : nil
        }
        executor.projectlessWriteSelectionCurrent = { selected in
            f.phases.isActive(phase) && handoff.permits(selected) && pendingCurrent(handoff, selected)
        }
        var accepted = false
        executor.projectlessFirstWriteCompleted = { file in
            handoff.recordFirstWrite(file)
            do {
                let result = try handoff.commit(bridge: f.bridge, sessionID: f.a, root: root, projectName: "Synthetic")
                #expect(result == .registeredAndBound)
                if result != nil { accepted = acceptTransition(handoff) }
            } catch { Issue.record("Synthetic first write binding failed: \(error)") }
        }
        let output = await executor.execute(.init(name: "write_file",
            arguments: ["path": "first.html", "content": Self.content]), userApproved: true)
        try #require(output.hasPrefix("ok: wrote") && handoff.firstWrittenFile != nil)
        #expect(accepted)
        #expect(try Data(contentsOf: f.project.appendingPathComponent("first.html")) == Data(Self.content.utf8))
        #expect(try Data(contentsOf: controlFile) == Data("HOME_FIRST_WRITE_CONTROL".utf8))
        #expect(try f.db.getSessionDirectory(sessionId: f.a) == root)
        #expect(try f.db.getSessionDirectory(sessionId: f.b) == Self.standalone)
        #expect(currentScope().owner.storedDirectory == root && currentScope().owner.sessionID == f.a)
        #expect(ownerCurrent())
        let reply = turn.replyTransport(console: nil)
        do { #expect(try await reply(output) == "same physical owner continued") }
        catch { Issue.record("Own committed first write lost its valid continuation: \(error)") }
        let wire = NonDirectFixtureWire.receipts(host)
        #expect(wire.count == 2)
        guard wire.count == 2 else { return }
        let expected = "http://\(host):8765\(path)"
        #expect(wire.map(\.url) == [expected, expected] && wire.map(\.method) == ["POST", "POST"])
        #expect(JSONValue.parsedIfJSON(wire[0].body) == options.requestBody(parts: [.text(prompt)], parameters: parameters))
        #expect(JSONValue.parsedIfJSON(wire[1].body) == options.requestBody(parts: [.text(output)], parameters: parameters))

        // The promotion receipt cannot be reused after even same-ID/same-path recreation.
        try #require(try f.db.deleteSession(id: f.a))
        try f.db.insertSession(id: f.a, projectId: root, title: "Synthetic recreated", directory: root,
            modelId: "fixture", providerId: "synthetic")
        #expect(try f.db.getSessionDirectory(sessionId: f.a) == root)
        #expect(!ownerCurrent())
        do {
            _ = try await reply("forbidden stale continuation")
            Issue.record("Recreated chat reused old Serve authorization")
        } catch {
            #expect(error is DirectRouteInvalidated || error is CancellationError)
        }
        #expect(NonDirectFixtureWire.receipts(host).count == 2)
    }


    @Test("Cold legacy project promotion continues through later model read and write in the selected root",
          arguments: [true, false])
    func legacyPromotedRootFurtherTools(fileBacked: Bool) async throws {
        let f = try Fixture(fileBacked: fileBacked)
        defer { f.cleanup() }
        let assistant = UUID().uuidString
        let prompt = "Create a file, read it, then create another file in the selected project."
        let phase = f.begin(prompt, assistantID: assistant)
        try ProjectTodoStore.saveItems([["id": "old", "content": "Standalone checklist sentinel", "status": "pending"]],
            projectPath: f.home.path, sessionID: f.a, isProjectless: true, database: f.db)
        let generation = try #require(f.db.startupReadReceipt)
        let original = try f.db.readOrdinaryHistoryScope(sessionID: f.a, expectedDirectory: Self.standalone,
            expectedGeneration: generation)
        let owner = try LegacyServeStoredDispatchOwner(bridge: f.bridge, scope: original)
        let beforeEvent = try #require(LegacyServeEventScope.resolve(sessionID: f.a, originalRoot: f.home.path,
            originallyProjectless: true, owner: owner))
        #expect(beforeEvent.isProjectless && beforeEvent.projectRoot == f.home.path)
        #expect(LegacyServeEventScope.resolve(sessionID: f.b, originalRoot: f.home.path,
            originallyProjectless: true, owner: owner) == nil)
        let authorize: DirectRequestDispatch.Authorization = {
            guard f.phases.isActive(phase), owner.current() else { throw DirectRouteInvalidated() }
        }
        let handoff = try ProjectlessFirstWriteHandoff(bridge: f.bridge, sessionID: f.a, directory: Self.standalone)
        let root = try #require(handoff.select(f.project))
        let homeFirst = f.home.appendingPathComponent("first.html"), homeSecond = f.home.appendingPathComponent("second.txt")
        try Data("HOME_FIRST_CONTROL".utf8).write(to: homeFirst)
        try Data("HOME_SECOND_CONTROL".utf8).write(to: homeSecond)
        let sql = try #require(f.db.db)
        let prefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root)
        #expect(try sql.scalar("SELECT count(*) FROM sqlite_master WHERE name=? COLLATE BINARY",
            prefix + "_project_metadata") as? Int64 == 0)

        let host = UUID().uuidString.lowercased() + ".legacy-promoted-tools.invalid"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NonDirectFixtureWire.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); NonDirectFixtureWire.finish(host) }
        let path = "/session/\(f.a)/message"
        let write = WebToolCall(name: "write_file", arguments: ["path": "first.html", "content": Self.content])
        let read = WebToolCall(name: "read_file", arguments: ["path": "first.html"])
        let secondWrite = WebToolCall(name: "write_file", arguments: ["path": "second.txt", "content": "SELECTED_SECOND"])
        let finalText = "Same project complete."
        let responses = try [write, read, secondWrite].map(Self.legacyToolResponse) + [Self.legacyTextResponse(finalText)]
        NonDirectFixtureWire.register(host, [path: responses], hold: nil)
        let options = MessageSendOptions(agent: "build", modelID: "fixture", providerID: "synthetic", messageID: "original-human")
        let parameters = ModelCallParameters(maxTokens: 512)
        let turn = SessionModelTurn(sessionID: f.a, options: options,
            client: MimoServeClient(host: host, port: 8765, session: session), parameters: parameters,
            authorizeDispatch: authorize, recordRequestTrace: { _ in })
        let initial = try await turn.start(parts: [.text(prompt)])
        let firstText = try #require(SessionSendLogic.assistantResponse(from: initial)?.textContent)
        let firstCall = try #require(WebToolProtocolEmulator.parseToolCalls(from: firstText).first)
        #expect(DirectTurnEngineState.fingerprint(firstCall) == DirectTurnEngineState.fingerprint(write))

        var executor = ProjectWebToolExecutor(projectRoot: f.home.path, sessionId: f.a, messageId: assistant,
            accessLevel: .askBeforeChanges, isProjectless: true, homeDirectory: f.home,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: f.home)))
        var pickerCount = 0, accepted = false
        executor.projectlessWritePrompt = { _ in
            pickerCount += 1
            return owner.bindPendingHandoff(handoff, root: root) ? root : nil
        }
        executor.projectlessWriteSelectionCurrent = { selected in
            f.phases.isActive(phase) && owner.permitsPendingHandoff(handoff, root: selected)
        }
        executor.projectlessFirstWriteCompleted = { file in
            handoff.recordFirstWrite(file)
            do {
                let outcome = try handoff.commit(bridge: f.bridge, sessionID: f.a, root: root, projectName: "Synthetic")
                #expect(outcome == .registeredAndBound)
                // Same file-backed program DB and the same lazy wizard open as AppState after new binding.
                if fileBacked { #expect(f.bridge.clearSpecWizardDraft(projectPath: root)) }
                if outcome != nil { accepted = owner.adoptCommittedHandoff(handoff) }
            } catch { Issue.record("Synthetic projectless transition failed: \(error)") }
        }
        let state = DirectTurnEngineState()
        let presenter = LegacyOwnerPresenter {}
        let runtime = LocalTurnToolRuntime(executor: executor, state: state, presenter: presenter,
            assistantID: assistant, sessionID: f.a, projectRoot: f.home.path, agentMode: .build,
            accessLevel: { .askBeforeChanges }, phases: f.phases, turn: phase,
            physicalOwnerCurrent: { do { try authorize(); return true } catch { return false } },
            legacyProjectlessOwner: owner)
        // A mismatched runtime cannot borrow this otherwise valid legacy owner.
        let foreign = LocalTurnToolRuntime(executor: executor, state: .init(), presenter: LegacyOwnerPresenter {},
            assistantID: assistant, sessionID: f.b, projectRoot: f.home.path, agentMode: .build,
            accessLevel: { .askBeforeChanges }, phases: f.phases, turn: phase,
            physicalOwnerCurrent: { do { try authorize(); return true } catch { return false } },
            legacyProjectlessOwner: owner)
        #expect(await foreign.executeOutcome(read).disposition == .cancelled)
        // The old root's identical read and write approval must never survive the handoff.
        state.repeatCache.record(call: read, result: "HOME_FIRST_CONTROL")
        state.approvedCalls.insert(DirectTurnEngineState.fingerprint(secondWrite))
        state.destructiveApproved.insert(DirectTurnEngineState.fingerprint(secondWrite))
        let firstVerdict = await runtime.approve(firstCall, afterExternalRead: false)
        try #require(firstVerdict == .allow)
        let firstResult = await runtime.executeOutcome(firstCall)
        try #require(firstResult.disposition == .observed && firstResult.text.hasPrefix("ok: wrote"))
        try #require(accepted && owner.current())
        #expect(owner.scope.storage.generation == original.storage.generation)
        #expect(owner.scope.storage.schemaVersion > original.storage.schemaVersion)
        #expect(try sql.scalar("PRAGMA schema_version") as? Int64 == owner.scope.storage.schemaVersion)
        #expect(runtime.executor.projectRoot.utf8.elementsEqual(root.utf8) && !runtime.executor.isProjectless)
        #expect(runtime.executor.undoManager == nil && runtime.executor.projectSearchScope == nil)
        let afterEvent = try #require(LegacyServeEventScope.resolve(sessionID: f.a, originalRoot: f.home.path,
            originallyProjectless: true, owner: owner))
        #expect(!afterEvent.isProjectless && afterEvent.projectRoot.utf8.elementsEqual(root.utf8))
        #expect(LegacyServeEventScope.resolve(sessionID: f.b, originalRoot: f.home.path,
            originallyProjectless: true, owner: owner) == nil)
        let selectedArtifact = f.project.appendingPathComponent("second.txt").path
        let artifactArguments = ["path": selectedArtifact, "content": "not in display"]
        #expect(TurnArtifactsLogic.timelineArguments(tool: "write_file", arguments: artifactArguments,
            projectRoot: beforeEvent.projectRoot) == "{}")
        #expect(TurnArtifactsLogic.timelineArguments(tool: "write_file", arguments: artifactArguments,
            projectRoot: afterEvent.projectRoot) == NativeToolCall.jsonArguments(["path": selectedArtifact]))
        try ProjectTodoStore.saveItems([["id": "project", "content": "Selected checklist marker", "status": "pending"]],
            projectPath: afterEvent.projectRoot, sessionID: f.a, isProjectless: afterEvent.isProjectless, database: f.db)
        let projectTodos = ProjectTodoStore.loadItems(projectPath: afterEvent.projectRoot, sessionID: f.a,
            isProjectless: afterEvent.isProjectless, database: f.db)
        let oldTodos = ProjectTodoStore.loadItems(projectPath: beforeEvent.projectRoot, sessionID: f.a,
            isProjectless: beforeEvent.isProjectless, database: f.db)
        #expect(projectTodos.map { $0["content"] as? String } == ["Selected checklist marker"])
        #expect(oldTodos.map { $0["content"] as? String } == ["Standalone checklist sentinel"])
        #expect(owner.current())
        #expect(state.repeatCache.cachedResult(for: read) == nil)
        #expect(!state.approvedCalls.contains(DirectTurnEngineState.fingerprint(secondWrite)))
        #expect(!state.destructiveApproved.contains(DirectTurnEngineState.fingerprint(secondWrite)))

        let reply = turn.replyTransport(console: nil)
        let readText = try await reply(firstResult.text)
        let nextRead = try #require(WebToolProtocolEmulator.parseToolCalls(from: readText).first)
        #expect(DirectTurnEngineState.fingerprint(nextRead) == DirectTurnEngineState.fingerprint(read))
        let readVerdict = await runtime.approve(nextRead, afterExternalRead: false)
        try #require(readVerdict == .allow)
        let readResult = await runtime.executeOutcome(nextRead)
        try #require(readResult.disposition == .observed && !readResult.cachedReplay)
        #expect(readResult.text.contains(Self.content) && !readResult.text.contains("HOME_FIRST_CONTROL"))
        let secondText = try await reply(readResult.text)
        let nextWrite = try #require(WebToolProtocolEmulator.parseToolCalls(from: secondText).first)
        #expect(DirectTurnEngineState.fingerprint(nextWrite) == DirectTurnEngineState.fingerprint(secondWrite))
        let beforeApproval = presenter.approvals.count
        let nextVerdict = await runtime.approve(nextWrite, afterExternalRead: false)
        try #require(nextVerdict == .allow && presenter.approvals.count == beforeApproval + 1)
        let secondResult = await runtime.executeOutcome(nextWrite)
        try #require(secondResult.disposition == .observed && secondResult.text.hasPrefix("ok: wrote"))
        #expect(try await reply(secondResult.text) == finalText)
        #expect(pickerCount == 1)
        #expect(try Data(contentsOf: f.project.appendingPathComponent("first.html")) == Data(Self.content.utf8))
        #expect(try Data(contentsOf: f.project.appendingPathComponent("second.txt")) == Data("SELECTED_SECOND".utf8))
        #expect(try Data(contentsOf: homeFirst) == Data("HOME_FIRST_CONTROL".utf8))
        #expect(try Data(contentsOf: homeSecond) == Data("HOME_SECOND_CONTROL".utf8))
        #expect(try f.db.getSessionDirectory(sessionId: f.a) == root)
        #expect(try f.db.getSessionDirectory(sessionId: f.b) == Self.standalone)
        let wire = NonDirectFixtureWire.receipts(host)
        try #require(wire.count == 4)
        #expect(wire.allSatisfy { $0.url == "http://\(host):8765\(path)" && $0.method == "POST" })
        let bodies = [prompt, firstResult.text, readResult.text, secondResult.text]
        for (receipt, body) in zip(wire, bodies) {
            #expect(JSONValue.parsedIfJSON(receipt.body) == options.requestBody(parts: [.text(body)], parameters: parameters))
        }
        // A later unrelated DDL is not part of the one sanctioned namespace transition.
        try sql.execute("CREATE TABLE synthetic_unrelated_projectless_ddl(marker INTEGER)")
        #expect(!owner.current())
        #expect(LegacyServeEventScope.resolve(sessionID: f.a, originalRoot: f.home.path,
            originallyProjectless: true, owner: owner) == nil)
        let stale = await runtime.executeOutcome(nextWrite)
        #expect(stale.disposition == .cancelled)
        #expect(try Data(contentsOf: f.project.appendingPathComponent("second.txt")) == Data("SELECTED_SECOND".utf8))
        #expect(NonDirectFixtureWire.receipts(host).count == 4)
    }

    @Test("Cold registered Serve owner survives the actual post-first-response project-manager and snapshot open",
          arguments: ContextMode.allCases)
    func legacyColdRegisteredNamespace(_ mode: ContextMode) async throws {
        let f = try Fixture(fileBacked: true)
        defer { f.cleanup() }
        let database = f.db
        let connection = try #require(database.db)
        let root = ChatSession.normalizedPath(f.project.path)
        let registered = UUID().uuidString
        try database.insertProject(id: root, name: "Synthetic registered", path: root)
        try database.insertSession(id: registered, projectId: root, title: "Cold registered", directory: root)
        let generation = try #require(database.startupReadReceipt)
        let prefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root)
        let snapshots = prefix + "_snapshots"
        let memory = prefix + "_memory_chunks"
        try #require(try connection.scalar("SELECT 1 FROM main.sqlite_master WHERE name=?", snapshots) == nil)
        try #require(try connection.scalar("SELECT 1 FROM main.sqlite_master WHERE name=?", memory) == nil)

        let activity = WorkspaceChatActivity()
        f.store.currentSessionID = registered
        let settled = try #require(try OrdinarySuccessorAdmission.capture(sessionID: registered,
            directory: root, bridge: f.bridge, store: f.store, phases: f.phases, activity: activity))
        let providerID = "synthetic-cold-serve"
        let route = SendRouteResolver.route(selectedProviderID: providerID, selectedModel: "synthetic",
            serverConnected: true, isACP: false, customProviders: [], localProviders: [],
            serverProviderIDs: [providerID], credentialLookup: nil)
        try #require(route == .mimoServe)
        let captured = try OrdinarySuccessorAdmission.prepareProjectScope(settled, route: route,
            mode: mode, database: database)
        try OrdinarySuccessorAdmission.recheck(captured, sessionID: registered,
            bridge: f.bridge, store: f.store, phases: f.phases, activity: activity)
        #expect(captured.owner == settled.owner && captured.storage.generation == generation)
        #expect(captured.storage.schemaVersion > settled.storage.schemaVersion)
        #expect(try connection.scalar("SELECT 1 FROM main.sqlite_master WHERE name=?", snapshots) as? Int64 == 1)
        #expect(try connection.scalar("SELECT 1 FROM main.sqlite_master WHERE name=?", memory) as? Int64 == 1)

        // The exact projectless owner has no namespace to precreate; do not infer its fallback working directory.
        let standalone = try database.readOrdinaryHistoryScope(sessionID: f.a, expectedDirectory: Self.standalone,
            expectedGeneration: generation)
        let unchanged = try OrdinarySuccessorAdmission.prepareProjectScope(standalone, route: route,
            mode: mode, database: database)
        #expect(unchanged.owner == standalone.owner && unchanged.storage == standalone.storage)

        let owner = try LegacyServeStoredDispatchOwner(bridge: f.bridge, scope: captured)
        let assistant = UUID().uuidString
        let prompt = "Read one synthetic registered project file."
        f.store.append(.init(role: .user, content: prompt, isFinished: true), to: registered)
        let phase = f.phases.begin(sessionID: registered, assistantID: assistant)
        f.store.append(.init(id: assistant, role: .assistant, content: "", isStreaming: true), to: registered)
        let authorize: DirectRequestDispatch.Authorization = {
            guard f.phases.isActive(phase), owner.current() else { throw DirectRouteInvalidated() }
        }
        let host = UUID().uuidString.lowercased() + ".cold-registered-serve.invalid"
        let path = "/session/\(registered)/message"
        let first = try Self.legacyTextResponse("COLD_REGISTERED_FIRST")
        let reply = try Self.legacyTextResponse("COLD_REGISTERED_CONTINUED")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NonDirectFixtureWire.self]
        let session = URLSession(configuration: configuration)
        NonDirectFixtureWire.register(host, [path: [first, reply]], hold: nil)
        defer { session.invalidateAndCancel(); NonDirectFixtureWire.finish(host) }
        let turn = SessionModelTurn(sessionID: registered, options: .init(agent: "build"),
            client: .init(host: host, port: 8765, session: session),
            parameters: .init(), authorizeDispatch: authorize, recordRequestTrace: { _ in })
        let initial = try await turn.start(parts: [.text(prompt)])
        try #require(SessionSendLogic.assistantResponse(from: initial)?.textContent == "COLD_REGISTERED_FIRST")
        try #require(NonDirectFixtureWire.receipts(host).count == 1)

        // This is the same pooled database open and snapshot/side-table schema path
        // invoked by ProjectUndoManager after the first legacy response. Only its
        // explicit synthetic file is supplied, never the process-global home.
        let manager = try ProjectDatabaseManager.manager(forProjectPath: root, homeDirectory: f.home)
        try ProjectSnapshotManager.createTable(db: manager.db, table: snapshots)
        try ProjectSideTableSchema.createAll(db: manager.db, tablePrefix: prefix)
        #expect(manager.databaseFileURL.path == database.dbPath)
        #expect(try manager.db.scalar("PRAGMA schema_version") as? Int64 == captured.storage.schemaVersion)
        #expect(owner.current())
        do {
            let relay = turn.replyTransport(console: nil)
            let result = try await relay("COLD_REGISTERED_TOOL_RESULT")
            #expect(result == "COLD_REGISTERED_CONTINUED")
        } catch {
            Issue.record("Owned Serve reply was refused after the first lazy namespace open: \(error)")
        }
        let receipts = NonDirectFixtureWire.receipts(host)
        #expect(receipts.count == 2)
        #expect(receipts.allSatisfy { $0.method == "POST" && $0.url == "http://\(host):8765\(path)" })
        #expect(try database.getSessionDirectory(sessionId: f.a) == Self.standalone)
        #expect(try database.getSessionDirectory(sessionId: f.b) == Self.standalone)
    }

    private static func legacyToolResponse(_ call: WebToolCall) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: ["name": call.name, "args": call.arguments],
            options: [.sortedKeys])
        return try legacyTextResponse("```tool\n" + String(decoding: json, as: UTF8.self) + "\n```")
    }

    private static func legacyTextResponse(_ content: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["info": ["role": "assistant"],
            "parts": [["type": "text", "text": content]]])
    }

    private enum LegacyToolRetirement: String, CaseIterable, Sendable {
        case beforeApproval, duringVerdict, afterApproval, current
    }

    @MainActor private final class LegacyOwnerPresenter: TurnApprovalPresenter {
        var approvals: [PendingToolApproval] = []
        let retireDuringVerdict: () -> Void
        init(retireDuringVerdict: @escaping () -> Void) { self.retireDuringVerdict = retireDuringVerdict }
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) { self.approvals += approvals }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool {
            retireDuringVerdict()
            return true
        }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    private final class LegacySyntheticMCP: MCPToolCalling {
        let descriptor = MCPToolDescriptor(serverID: "fixture", name: "lookup", description: "synthetic",
            inputSchemaJSON: #"{"type":"object","properties":{"synthetic":{"type":"string"}}}"#)
        let dispatches = SendableBox(0)
        func mcpDescriptor(forQualifiedName qualifiedName: String) -> MCPToolDescriptor? {
            qualifiedName == descriptor.qualifiedName ? descriptor : nil
        }
        func mcpCall(qualifiedName: String, arguments: [String: String]) throws -> String {
            dispatches.mutate { $0 += 1 }
            return "SYNTHETIC_MCP_RESULT"
        }
    }

    @Test("After actual legacy first POST, retiring captured owner vetoes approval/dispatch; live manual and MCP calls retain policy",
        arguments: LegacyToolRetirement.allCases)
    private func legacyLocalToolOwnerAfterPOST(_ retirement: LegacyToolRetirement) async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let root = ChatSession.normalizedPath(f.project.path)
        try #require(try f.db.bindSessionToProject(sessionId: f.a, projectId: root, directory: root,
            projectNameIfMissing: "Synthetic", expectedStoredProjectID: Self.standalone) == .registeredAndBound)
        let assistant = UUID().uuidString
        let prompt = "Write a fixture file only."
        let phase = f.begin(prompt, assistantID: assistant)
        let generation = try #require(f.db.startupReadReceipt)
        let scope = try f.db.readOrdinaryHistoryScope(sessionID: f.a, expectedDirectory: root, expectedGeneration: generation)
        let owner = try LegacyServeStoredDispatchOwner(bridge: f.bridge, scope: scope)
        let epoch = UUID()
        let liveEpoch = SendableBox(epoch)
        let authorize: DirectRequestDispatch.Authorization = {
            guard f.phases.isActive(phase), owner.current(), liveEpoch.value == epoch else {
                throw DirectRouteInvalidated()
            }
        }

        let host = UUID().uuidString.lowercased() + ".legacy-local-tools.invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NonDirectFixtureWire.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); NonDirectFixtureWire.finish(host) }
        let path = "/session/\(f.a)/message"
        let first = Data(#"{"info":{"role":"assistant"},"parts":[{"type":"text","text":"ordinary local action"}]}"#.utf8)
        let next = Data(#"{"info":{"role":"assistant"},"parts":[{"type":"text","text":"original model continued"}]}"#.utf8)
        NonDirectFixtureWire.register(host, [path: [first, next]], hold: nil)
        let turn = SessionModelTurn(sessionID: f.a, options: .init(agent: "build"),
            client: .init(host: host, port: 8765, session: session),
            parameters: .init(), authorizeDispatch: authorize, recordRequestTrace: { _ in })
        let initial = try await turn.start(parts: [.text(prompt)])
        try #require(SessionSendLogic.assistantResponse(from: initial)?.textContent == "ordinary local action")
        try #require(NonDirectFixtureWire.receipts(host).count == 1)
        let presenter = LegacyOwnerPresenter {
            if retirement == .duringVerdict { liveEpoch.set(UUID()) }
        }
        let mcp = LegacySyntheticMCP()
        var executor = ProjectWebToolExecutor(projectRoot: root, sessionId: f.a, messageId: assistant,
            accessLevel: .askBeforeChanges, homeDirectory: f.home,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: f.home)))
        executor.mcpRuntime = mcp
        let runtime = LocalTurnToolRuntime(executor: executor, state: .init(), presenter: presenter,
            assistantID: assistant, sessionID: f.a, projectRoot: root, agentMode: .build,
            accessLevel: { .askBeforeChanges }, phases: f.phases, turn: phase,
            physicalOwnerCurrent: {
                do { try authorize(); return true } catch { return false }
            })
        let target = f.project.appendingPathComponent("owned.txt")
        let write = WebToolCall(name: "write_file", arguments: ["path": "owned.txt", "content": "physical marker"])
        if retirement == .beforeApproval { liveEpoch.set(UUID()) }
        let verdict = await runtime.approve(write, afterExternalRead: false)
        switch retirement {
        case .beforeApproval:
            #expect(verdict != .allow && presenter.approvals.isEmpty)
        case .duringVerdict:
            #expect(verdict != .allow && presenter.approvals.count == 1)
        case .afterApproval, .current:
            try #require(verdict == .allow && presenter.approvals.count == 1)
        }
        if retirement == .afterApproval { liveEpoch.set(UUID()) }
        #expect(f.phases.isActive(phase))
        let result = await runtime.executeOutcome(write)
        let relay = turn.replyTransport(console: nil)
        if retirement == .current {
            try #require(result.disposition == .observed && result.text.hasPrefix("ok: wrote"))
            #expect(try Data(contentsOf: target) == Data("physical marker".utf8))
            let mcpCall = WebToolCall(name: mcp.descriptor.qualifiedName, arguments: ["synthetic": "marker"])
            try #require(await runtime.approve(mcpCall, afterExternalRead: false) == .allow)
            let mcpResult = await runtime.executeOutcome(mcpCall)
            #expect(mcpResult.disposition == .observed && mcpResult.text.contains("SYNTHETIC_MCP_RESULT"))
            #expect(mcp.dispatches.value == 1 && presenter.approvals.count == 2)
            #expect(try await relay(result.text) == "original model continued")
            #expect(NonDirectFixtureWire.receipts(host).count == 2)
        } else {
            #expect(result.disposition == .cancelled)
            #expect(!FileManager.default.fileExists(atPath: target.path))
            let mcpCall = WebToolCall(name: mcp.descriptor.qualifiedName, arguments: ["synthetic": "marker"])
            #expect(await runtime.approve(mcpCall, afterExternalRead: false) != .allow)
            #expect(await runtime.executeOutcome(mcpCall).disposition == .cancelled)
            #expect(mcp.dispatches.value == 0)
            do {
                _ = try await relay(result.text)
                Issue.record("Retired owner got an extra model reply")
            } catch {
                #expect(error is DirectRouteInvalidated || error is CancellationError)
            }
            #expect(NonDirectFixtureWire.receipts(host).count == 1)
        }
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
