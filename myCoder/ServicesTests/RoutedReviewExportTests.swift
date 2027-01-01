#if DEBUG
import Foundation
import SwiftUI
import Testing
import Darwin
@testable import MyCoderStorage
@testable import MyCoderCore
@testable import MyCoderServices
import MyCoderTestSupport

/// In-memory physical request seam; the real role request builder, captured
/// identity, quota admission and response decoder run without a socket.
private actor ReviewExportWire: LocalReaderFixtureTransport {
    private let model: String
    private let replies: [Data]
    private var bodies: [Data] = []
    private var refusals = 0

    init(model: String, replies: [Data]) { self.model = model; self.replies = replies }

    func get(url: String, headers: [String: String]) async -> (Int, Data)? {
        refusals += 1
        return nil
    }

    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        let object: [String: Any]?
        do { object = try JSONSerialization.jsonObject(with: body) as? [String: Any] }
        catch { object = nil }
        guard url == "http://127.0.0.1:1/v1/chat/completions", headers["Authorization"] == nil,
              headers["Cookie"] == nil, let object,
              object["model"] as? String == model,
              let messages = object["messages"] as? [[String: Any]], !messages.isEmpty,
              replies.indices.contains(bodies.count) else {
            refusals += 1
            return (400, Data(#"{"error":"unexpected fixture request"}"#.utf8))
        }
        let index = bodies.count
        bodies.append(body)
        return (200, replies[index])
    }

    func receipts() -> ([Data], Int) { (bodies, refusals) }
}

@MainActor
@Suite("Astra item 5: long review and stored chat export", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_ROUTED_REVIEW_EXPORT"] == "1"))
struct RoutedReviewExportTests {
    private static let prompt = "Review the eight synthetic project files."
    private static let finding = "ROUTED-REVIEW-FINDING-7"
    private static let execution = "ROUTED-EXECUTION-ANSWER"
    private static let correction = "ROUTED-CORRECTION-ANSWER"
    private static let model = "review-export-fixture"
    private static let cleanReview = #"{"issues":[],"complete":true}"#

    /// The same ordinary persisted warning and assistant delivery as the UI presenter.
    /// Writers deliberately return synthetic text; the reader role, access fence,
    /// actual project-file reads, role transport, graph and export run in production code.
    @MainActor
    private final class StoredPresenter: RoutedTurnPresenter {
        let db: DatabaseManager
        let store: MessageStore
        let phases: TurnPhaseCenter
        let route: RotationTarget
        let chat: String
        var turn: TurnPhaseCenter.Turn
        private(set) var correctionInputs: [String] = []
        private(set) var entries: [TurnRouteJournalEntry] = []
        private(set) var finished = false
        private(set) var finalWriterAnswered = false
        private(set) var correctionID: String?

        init(db: DatabaseManager, store: MessageStore, phases: TurnPhaseCenter,
             route: RotationTarget, chat: String, turn: TurnPhaseCenter.Turn) {
            self.db = db; self.store = store; self.phases = phases; self.route = route
            self.chat = chat; self.turn = turn
        }

        func showRouteProgress(role: ModelRole, assignment: ModelAssignment, messageID: String?) {}

        func appendRouteNotice(_ text: String, sessionID: String?) {
            #expect(sessionID == chat)
            store.append(TurnNoticeBuilder.warningNotice(text), to: sessionID)
        }

        func startCorrectionMessage(sessionID: String?) -> String {
            #expect(sessionID == chat && phases.isActive(turn))
            let id = UUID().uuidString
            correctionID = id
            turn = phases.begin(sessionID: sessionID, assistantID: id, continuing: turn)
            store.append(Message(id: id, role: .assistant, content: "", isStreaming: true), to: sessionID)
            return id
        }

        func markWriterTextOnly(messageID: String) { Issue.record("Writer unexpectedly became text-only") }

        func runWriter(target: RoutedToolTurnLogic.WriterTarget, text: String, messageID: String,
                       input: RoutedToolTurnInput) async -> String {
            guard turn.assistantID == messageID, input.sendSessionID == chat else {
                return RoutedToolTurnInput.capturedOwnerRefusal
            }
            // A real writer enters requesting before delivery; a preparing
            // attempt cannot falsely transition directly to finished.
            guard phases.move(to: .requesting, for: turn) else {
                return RoutedToolTurnInput.capturedOwnerRefusal
            }
            let isCorrection = correctionID == messageID
            if isCorrection { correctionInputs.append(text) }
            let answer = isCorrection ? RoutedReviewExportTests.correction : RoutedReviewExportTests.execution
            let updated = store.updateLiveAssistantReply(for: turn, phases: phases) {
                $0.content = answer
                $0.parts = [.text(answer)]
                $0.isFinished = true
                $0.setStreaming(false)
            }
            #expect(updated)
            return answer
        }

        func finish(_ input: RoutedToolTurnInput, messageID: String, entries: [TurnRouteJournalEntry],
                    text: String?, writerAnswered: Bool) {
            self.entries = entries
            finalWriterAnswered = writerAnswered
            finished = store.deliverRoutedToolReply(for: turn, messageID: messageID, phases: phases,
                entries: entries, text: text, writerAnswered: writerAnswered,
                finish: { phases.move(to: .finished, for: $0) })
            store.streamingWriter.flushAll()
        }

        func isCapturedReaderCurrent(_ scope: CapturedRoutedReaderScope) -> Bool {
            guard phases.isActive(turn), scope.registry.owner.sessionID == chat else { return false }
            do { return try db.isRoutedProjectRegistryCurrent(scope.registry) }
            catch { return false }
        }

        func isCapturedReaderDirectRouteCurrent(_ target: RotationTarget) -> Bool {
            CapturedRoutedWriterRoutes.same(route, target)
        }
    }

    /// Refuse before storage or file access unless physical scratch and logs
    /// are private. Request diagnostics and quota use the isolated memory domain.
    private func isolatedScratch() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        try #require(env["MIMO_TEST_MODE"] == "1" && TestRunDetector.isRunningTests)
        let raw = try #require(env["MYCODER_TEST_TMP"])
        let components = raw.split(separator: "/")
        try #require(raw.hasPrefix("/") && !raw.utf8.contains(0) && !components.isEmpty
            && !components.contains(".") && !components.contains(".."))
        let input = "/" + components.joined(separator: "/")
        let spelling = input.hasPrefix("/tmp/") || input.hasPrefix("/var/folders/") ? "/private" + input : input
        try #require(spelling.hasPrefix("/private/tmp/") || spelling.hasPrefix("/private/var/folders/"))
        let resolved = try #require(spelling.withCString { realpath($0, nil) })
        defer { free(resolved) }
        try #require(String(cString: resolved) == spelling)
        var info = stat()
        try #require(spelling.withCString { lstat($0, &info) } == 0)
        try #require(getuid() != 0 && getuid() == geteuid() && info.st_uid == geteuid())
        try #require(info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            && info.st_mode & mode_t(0o7777) == mode_t(0o700))
        let scratch = URL(fileURLWithPath: spelling, isDirectory: true)
        try #require(canonical(ProjectDatabaseManager.defaultHomeDirectory)
            == spelling + "/mycoder-tests/default-home")
        try #require(AppLog.scopedTestLogDestination != nil)
        return scratch
    }

    private func canonical(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasPrefix("/tmp/") || path.hasPrefix("/var/folders/") ? "/private" + path : path
    }

    /// - Input: sequence of distinct file paths and exact response data.
    /// - Output: ten physical responses: eight tools, a finding and a clean re-review.
    /// - What: the provider never returns the marker text of any project file.
    /// - Dependencies: OpenAI response JSON and role text tool protocol.
    private func replies() throws -> [Data] {
        let fence = String(repeating: "\u{0060}", count: 3)
        let reads = (1...8).map { index in
            fence + "tool\n" + #"{"name":"read_file","args":{"path":"review-\#(index).txt"}}"#
                + "\n" + fence
        }
        let finding = #"{"issues":["\#(Self.finding)"],"complete":false}"#
        return try (reads + [finding, Self.cleanReview]).enumerated().map { index, content in
            let payload: [String: Any] = [
                "id": "review-fixture-\(index + 1)",
                "choices": [["message": ["role": "assistant", "content": content], "finish_reason": "stop"]],
                "usage": ["prompt_tokens": index + 1, "completion_tokens": 1]
            ]
            return try JSONSerialization.data(withJSONObject: payload)
        }
    }

    private struct Fixture {
        let root: URL
        let markerText: [String]
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let phases: TurnPhaseCenter
        let store: MessageStore
        let chat: String
        let firstID: String
        let predecessor: OrdinaryStoredHistoryScope
        let registry: CapturedRoutedProjectRegistryWitness
    }

    /// Create new file-backed SQLite under the exclusive fixture and populate
    /// its registered owner. Neither a shared DB nor prefabricated export rows are used.
    private func makeFixture(_ root: URL) throws -> Fixture {
        let markers = try (1...8).map { index -> String in
            let value = "REVIEW-FILE-EVIDENCE-\(index)-\(UUID().uuidString)"
            try value.write(to: root.appendingPathComponent("review-\(index).txt"), atomically: true, encoding: .utf8)
            return value
        }
        let db = DatabaseManager(preparingAt: root.appendingPathComponent("transcript.sqlite3"))
        let chat = UUID().uuidString, first = UUID().uuidString
        try db.insertProject(id: root.path, name: "Review fixture", path: root.path)
        try db.insertSession(id: chat, projectId: root.path, title: "Review export", directory: root.path)
        let phases = TurnPhaseCenter()
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let store = MessageStore(bridge: bridge, historyTurnPhases: phases,
                                 initialRenderAppearance: (.black, true))
        store.loadFromDatabase(sessionId: chat, limit: 20)
        store.append(Message(role: .user, content: Self.prompt, isFinished: true), to: chat)
        store.append(Message(id: first, role: .assistant, content: "", isStreaming: true), to: chat)
        let generation = try #require(db.startupReadReceipt)
        let predecessor = try db.readOrdinaryHistoryScope(sessionID: chat, expectedDirectory: root.path,
                                                          expectedGeneration: generation)
        let registry = try #require(try db.captureRoutedProjectRegistry(predecessor))
        return .init(root: root, markerText: markers, db: db, bridge: bridge, phases: phases,
                     store: store, chat: chat, firstID: first, predecessor: predecessor, registry: registry)
    }

    private func runGraph(_ fixture: Fixture, wire: ReviewExportWire) async throws -> StoredPresenter {
        let provider = LocalProviderConfig(id: "review-\(UUID().uuidString)", kind: .strata, port: 1,
                                           models: [Self.model])
        let assignment = ModelAssignment(providerID: provider.id, modelID: Self.model)
        let configuration = ModelRoutingConfiguration(mode: .perRole,
            assignments: [.execution: assignment, .review: assignment, .correction: assignment],
            enabledRoles: [.execution, .review, .correction], rolesUseTools: true)
        let syntheticTarget = RotationTarget(providerID: provider.id, baseURL: provider.apiBaseURL + "/v1",
                                             apiKey: nil, model: Self.model)
        let context = RoleTransportContext(customProviders: [], localProviders: [provider], serverProviders: [],
            serverConnected: false, serverPort: 1, agentMode: .build,
            requestDomain: .init(testLocalReader: syntheticTarget, wire: wire))
        let routes = CapturedRoutedWriterRoutes(configuration: configuration, primary: assignment, context: context)
        let route = try #require(routes.directReaderTarget(for: .review))
        let decision = HarnessDecision(intent: .explain, profile: .minimal, modules: [], instructions: [],
            usesPlannerInstructions: false, source: .catalog, reason: "Synthetic", isGeneral: false, tools: [])
        let contract = TurnToolContract(decision: decision, message: Self.prompt,
            route: .openAICompatible(baseURL: route.baseURL, apiKey: nil, model: Self.model), agentMode: .build,
            profile: nil, size: .small, goal: false, all: false, plannerUnavailable: false, mcpTools: [])
        let instruction = TurnDelivery.Instruction(text: "Synthetic", decision: decision, blocks: [], contract: contract)
        let captured = CapturedRoutedWriterAuthorization(registry: fixture.registry, routes: routes)
        let input = RoutedToolTurnInput(assistantID: fixture.firstID, sendSessionID: fixture.chat,
            request: Self.prompt, modelText: Self.prompt, files: [], images: [],
            preparation: .init(modelText: Self.prompt, status: .disabled), instruction: instruction, agentMode: .build,
            isProjectlessTurn: false, ordinaryPredecessorScope: fixture.predecessor,
            capturedWriterAuthorization: captured, capturedReaderRegistry: fixture.registry, capturedRoleRoutes: routes)
        let snapshot = RoutedTurnSnapshot(configuration: configuration, primary: assignment, context: context,
            availableModels: [provider.id: provider.models], visionSupport: [:], agentMode: .build,
            sessionID: fixture.chat, request: Self.prompt, images: [])
        let turn = fixture.phases.begin(sessionID: fixture.chat, assistantID: fixture.firstID)
        let presenter = StoredPresenter(db: fixture.db, store: fixture.store, phases: fixture.phases, route: route,
            chat: fixture.chat, turn: turn)
        await RoutedToolTurnRunner(input: input, snapshot: snapshot, presenter: presenter).run()
        return presenter
    }

    @Test("The exact in-memory route denies replacement before any transport request")
    func fixtureRouteRefusesChangedModelAndUnknownProvider() async throws {
        _ = try isolatedScratch()
        let provider = LocalProviderConfig(id: "review-denial-\(UUID().uuidString)", kind: .strata,
                                           port: 1, models: [Self.model, "changed-model"])
        let captured = RotationTarget(providerID: provider.id, baseURL: provider.apiBaseURL + "/v1",
                                      apiKey: nil, model: Self.model)
        let wire = ReviewExportWire(model: Self.model, replies: [])
        let domain = RoleRequestDomain(testLocalReader: captured, wire: wire)
        let context = RoleTransportContext(customProviders: [], localProviders: [provider], serverProviders: [],
            serverConnected: false, serverPort: 1, agentMode: .build, requestDomain: domain)
        // Deliberately omit RoleRequestExecutor's optional transport; the domain
        // owns the wire and cannot fall through to the default URLSession.
        let executor = RoleRequestExecutor(context: context)
        let changed = ModelAssignment(providerID: provider.id, modelID: "changed-model")
        await #expect(throws: DirectChatError.provider("The selected provider is unavailable.")) {
            _ = try await executor.send(role: .review, assignment: changed, input: Self.prompt)
        }
        let unknown = ModelAssignment(providerID: "fixture-unknown", modelID: Self.model)
        await #expect(throws: DirectRouteInvalidated.self) {
            _ = try await executor.send(role: .review, assignment: unknown, input: Self.prompt)
        }
        let (posts, refusals) = await wire.receipts()
        #expect(posts.isEmpty && refusals == 0)
    }

    @Test("Eight actual reader rounds, real correction notice and saved chat export after reload")
    func actualReviewBeyondSixAndPersistedChatExport() async throws {
        let scratch = try isolatedScratch()
        let root = scratch.appendingPathComponent("review-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Could not remove private review fixture: \(error)") }
        }
        let fixture = try makeFixture(root)
        defer { fixture.db.disconnectForReset() }
        let wire = ReviewExportWire(model: Self.model, replies: try replies())
        let presenter = try await runGraph(fixture, wire: wire)

        let (posts, refusals) = await wire.receipts()
        try #require(posts.count == 10 && refusals == 0)
        let ninth = try #require(try JSONSerialization.jsonObject(with: posts[8]) as? [String: Any])
        let messages = try #require(ninth["messages"] as? [[String: Any]])
        let evidence = try #require(messages.last?["content"] as? String)
        for value in fixture.markerText { #expect(evidence.contains(value)) }
        #expect(!evidence.contains("Tool budget is used up."))
        for (index, text) in fixture.markerText.enumerated() {
            #expect(try String(contentsOf: fixture.root.appendingPathComponent("review-\(index + 1).txt"),
                               encoding: .utf8) == text)
        }
        try #require(presenter.finished && presenter.finalWriterAnswered)
        #expect(presenter.correctionInputs.count == 1)
        #expect(presenter.correctionInputs.first?.contains(Self.finding) == true)
        let journal = presenter.entries
        #expect(journal.map(\.role) == [.execution, .review, .correction, .review])
        let allCompleted = journal.allSatisfy { $0.isCompleted }
        #expect(allCompleted)
        let reviews = journal.filter { $0.role == .review }
        try #require(reviews.count == 2)
        #expect(reviews[0].rawResponses?.count == 9 && reviews[1].rawResponses?.count == 1)
        #expect(reviews[0].usage?.outputTokens == 9 && reviews[1].usage?.outputTokens == 1)
        #expect(ReviewResponseParser.issues(from: reviews[0].result ?? "") == [Self.finding])
        #expect(ReviewResponseParser.issues(from: reviews[1].result ?? "") == [])
        let correctionID = try #require(presenter.correctionID)
        let expectedChips = RoutedTurnLogic.chips(entries: journal)
        try #require(expectedChips.count == 4)
        try verifyExport(fixture, correctionID: correctionID, expectedChips: expectedChips)
    }

    /// A separate connection to the persisted transcript and a fresh feed,
    /// followed by the same owner-scoped export hydration and builders as UI.
    private func verifyExport(_ fixture: Fixture, correctionID: String, expectedChips: [String]) throws {
        let reopened = DatabaseManager(preparingAt: fixture.root.appendingPathComponent("transcript.sqlite3"))
        defer { reopened.disconnectForReset() }
        let bridge = DatabaseBridge(db: reopened, projectHomeDirectory: fixture.root)
        let readStore = MessageStore(bridge: bridge, historyTurnPhases: TurnPhaseCenter(),
                                     initialRenderAppearance: (.black, true))
        readStore.loadFromDatabase(sessionId: fixture.chat, limit: 20)
        let snapshot = try #require(readStore.exportSnapshot(ownedBy: bridge))
        let source = bridge.hydrateExportSnapshot(snapshot, ownedBySession: fixture.chat)
        try #require(source.count == 4)
        #expect(source[0].role == .user && source[0].content == Self.prompt)
        #expect(source[1].id == fixture.firstID && source[1].content == Self.execution)
        #expect(source[2].role == .system && source[2].content.contains(Self.finding))
        #expect(source[3].id == correctionID && source[3].content == Self.correction)
        #expect(source[1].isFinished && source[3].isFinished && !source[3].isStreaming)
        let full = try #require(ChatExportLogic.content(for: .copyFullJSON, messages: source, title: "Review export"))
        let fullObject = try #require(try JSONSerialization.jsonObject(with: Data(full.utf8)) as? [String: Any])
        let rows = try #require(fullObject["messages"] as? [[String: Any]])
        try #require(rows.count == 4)
        #expect(rows[2]["role"] as? String == "system")
        #expect((rows[2]["content"] as? String)?.contains(Self.finding) == true)
        #expect(rows[3]["id"] as? String == correctionID && rows[3]["state"] as? String == "finished")
        let parts = try #require(rows[3]["parts"] as? [[String: Any]])
        let routeParts = parts.filter { $0["type"] as? String == "route_info" }
        try #require(routeParts.count == 1)
        #expect(routeParts[0]["chips"] as? [String] == expectedChips)
        let compact = try #require(ChatExportLogic.content(for: .saveJSON, messages: source, title: "Review export"))
        let destination = fixture.root.appendingPathComponent("export.json")
        try Data(compact.utf8).write(to: destination, options: .atomic)
        let persisted = try JSONSerialization.jsonObject(with: Data(contentsOf: destination))
        let doc = try #require(persisted as? [String: Any])
        let exported = try #require(doc["messages"] as? [[String: Any]])
        #expect(exported.count == 4)
        #expect(exported.contains { $0["role"] as? String == "System"
            && ($0["text"] as? String)?.contains(Self.finding) == true })
        #expect(exported.last?["text"] as? String == Self.correction)
        try verifyTextVariants(source, warning: source[2].content)
        // Actual raw role receipts are not chat rows; no synthetic journal was saved.
        #expect(!full.contains("review-fixture-9"))
        #expect(!compact.contains("review-fixture-9"))
    }

    /// - Input: the re-opened and hydrated real SQLite transcript.
    /// - Output: every non-JSON export keeps the real system author and final answer.
    /// - What: the warning must not be attributed to the assistant or stripped.
    /// - Dependencies: all six existing text/Markdown/HTML builders.
    private func verifyTextVariants(_ source: [Message], warning: String) throws {
        let expected = "User:\n\(Self.prompt)\n\n---\n\nAssistant:\n\(Self.execution)"
            + "\n\n---\n\nSystem:\n\(warning)\n\n---\n\nAssistant:\n\(Self.correction)"
        for variant: ChatExportVariant in [.copyPlain, .copyCalls, .copyResults, .saveText] {
            let value = try #require(ChatExportLogic.content(for: variant, messages: source, title: "Review export"))
            #expect(value == expected)
        }
        let markdown = try #require(ChatExportLogic.content(for: .saveMarkdown, messages: source, title: "Review export"))
        #expect(markdown.contains("## System\n\n" + warning))
        #expect(markdown.contains("## Assistant\n\n" + Self.correction))
        let html = try #require(ChatExportLogic.content(for: .saveHTML, messages: source, title: "Review export"))
        let systemBlock = try #require(html.range(of: #"<div class="system">"#))
        let nextAnswer = try #require(html[systemBlock.upperBound...].range(of: #"<div class="answer">"#))
        let warningHTML = html[systemBlock.upperBound..<nextAnswer.lowerBound]
        #expect(warningHTML.contains(Self.finding))
        #expect(html[nextAnswer.upperBound...].contains(Self.correction))
    }
}
#endif
