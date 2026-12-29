import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Scoped quoted directory failure repeat guard")
struct LocalReadRepeatGuardTests {
    private let level = AccessLevel.askBeforeChanges
    private let background = UUID()

    private func list(_ path: String) -> WebToolCall {
        WebToolCall(name: "list_dir", arguments: ["path": path])
    }

    @Test("Two actual typed failures precede denial; another action or new verdict resets the streak")
    func exactPhysicalFailureThreshold() {
        var cache = ToolCallRepeatCache()
        let owner = UUID()
        cache.bind(ownerID: owner)
        let a = list(#""/fixture/a""#)
        for _ in 0..<2 {
            guard case .execute(let ticket?) = cache.admit(a, ownerID: owner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
                Issue.record("physical failure suppressed prematurely")
                return
            }
            cache.complete(ticket, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: background)
        }
        guard case .repeatBlocked(let reason) = cache.admit(a, ownerID: owner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("third unchanged failure was not blocked")
            return
        }
        #expect(reason.contains("failed twice"))
        cache.allowExplicitRetry(a, ownerID: owner)
        guard case .execute(let ticket?) = cache.admit(a, ownerID: owner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("positive retry did not reset the streak")
            return
        }
        cache.complete(ticket, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: background)
        guard case .execute(nil) = cache.admit(list("."), ownerID: owner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("new work unexpectedly restricted")
            return
        }
        cache.record(call: list("."), result: "recorded success")
        for _ in 0..<2 {
            guard case .execute(let later?) = cache.admit(a, ownerID: owner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
                Issue.record("A B A retained pre-progress failures")
                return
            }
            cache.complete(later, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: background)
        }
        #expect(cache.cachedResult(for: list(".")) == "recorded success")
        guard case .repeatBlocked = cache.admit(a, ownerID: owner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("two new physical failures missing")
            return
        }
    }

    @Test("Retired owner, revision, access and duplicate completions cannot mint a new failure")
    func inFlightRevisionAndOwner() {
        var cache = ToolCallRepeatCache()
        let oldOwner = UUID()
        let owner = UUID()
        let a = list(#""/fixture/a""#)
        cache.bind(ownerID: oldOwner)
        guard case .execute(let retired?) = cache.admit(a, ownerID: oldOwner, accessLevel: level, localFailureEligible: true, backgroundRevision: background),
              case .execute(nil) = cache.admit(list("."), ownerID: oldOwner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("revision setup refused")
            return
        }
        cache.complete(retired, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: background)
        guard case .execute(let old?) = cache.admit(a, ownerID: oldOwner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("stale receipt blocked")
            return
        }
        cache.bind(ownerID: owner)
        cache.complete(old, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: background)
        guard case .stale = cache.admit(a, ownerID: oldOwner, accessLevel: level, localFailureEligible: true, backgroundRevision: background),
              case .execute(let first?) = cache.admit(a, ownerID: owner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("owner identity was not respected")
            return
        }
        cache.complete(first, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: background)
        cache.complete(first, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: background)
        guard case .execute(let second?) = cache.admit(a, ownerID: owner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("duplicate completion was counted twice")
            return
        }
        cache.complete(second, evidence: .missingQuotedListPath, accessLevel: .editAutomatically, backgroundRevision: background)
        guard case .execute = cache.admit(a, ownerID: owner, accessLevel: .editAutomatically, localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("access revision retained previous streak")
            return
        }
    }

    @Test("Relative quoted filenames, other tools, and untyped errors are not repeat-break evidence")
    func noRawTextOrRelativeNameAuthority() {
        var cache = ToolCallRepeatCache()
        let owner = UUID()
        cache.bind(ownerID: owner)
        for path in [#""literal""#, "'relative'", "/unquoted", #""/unterminated"#] {
            guard case .execute(nil) = cache.admit(list(path), ownerID: owner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
                Issue.record("nonqualifying literal argument was restricted")
                return
            }
        }
        let a = list(#""/fixture/a""#)
        for _ in 0..<3 {
            guard case .execute(let ticket?) = cache.admit(a, ownerID: owner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
                Issue.record("an untyped failure was counted")
                return
            }
            cache.record(call: a, result: "error: cannot list")
            cache.complete(ticket, evidence: nil, accessLevel: level, backgroundRevision: background)
        }
        let read = WebToolCall(name: "read_file", arguments: ["path": "note"])
        cache.record(call: read, result: "existing cached bytes")
        for _ in 0..<3 {
            guard case .execute(nil) = cache.admit(read, ownerID: owner, accessLevel: level, localFailureEligible: true, backgroundRevision: background) else {
                Issue.record("successful replay path was replaced")
                return
            }
            #expect(cache.cachedResult(for: read) == "existing cached bytes")
        }
    }

    @Test("A changed/unsettled background revision or unverified boundary retires a streak")
    func changedWorldAndBoundary() {
        var cache = ToolCallRepeatCache()
        let owner = UUID()
        let a = list(#""/fixture/a""#)
        let b = UUID()
        cache.bind(ownerID: owner)
        for _ in 0..<2 {
            guard case .execute(let t?) = cache.admit(a, ownerID: owner, accessLevel: level,
                    localFailureEligible: true, backgroundRevision: background) else {
                Issue.record("fixture failed to admit")
                return
            }
            cache.complete(t, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: background)
        }
        guard case .execute(nil) = cache.admit(a, ownerID: owner, accessLevel: level,
                    localFailureEligible: false, backgroundRevision: background),
              case .execute(let t?) = cache.admit(a, ownerID: owner, accessLevel: level,
                    localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("unverified boundary retained a streak")
            return
        }
        cache.complete(t, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: b)
        guard case .execute(nil) = cache.admit(a, ownerID: owner, accessLevel: level,
                    localFailureEligible: true, backgroundRevision: nil),
              case .execute(let first?) = cache.admit(a, ownerID: owner, accessLevel: level,
                    localFailureEligible: true, backgroundRevision: b) else {
            Issue.record("unsettled background retained a streak")
            return
        }
        cache.complete(first, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: b)
        guard case .execute(let second?) = cache.admit(a, ownerID: owner, accessLevel: level,
                    localFailureEligible: true, backgroundRevision: b) else {
            Issue.record("new epoch inherited old failures")
            return
        }
        cache.complete(second, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: b)
        guard case .repeatBlocked = cache.admit(a, ownerID: owner, accessLevel: level,
                    localFailureEligible: true, backgroundRevision: b) else {
            Issue.record("actual new failures not counted")
            return
        }
        // A start that completed between attempts has a distinct nonnil epoch.
        guard case .execute = cache.admit(a, ownerID: owner, accessLevel: level,
                    localFailureEligible: true, backgroundRevision: UUID()) else {
            Issue.record("changed quiescent background epoch was not honored")
            return
        }
    }

    @Test("Quoted Unicode aliases never share a byte-exact failure streak")
    func byteExactKey() {
        var cache = ToolCallRepeatCache()
        let owner = UUID()
        let a = list("\"/fixture/\u{00e9}\"")
        let b = list("\"/fixture/e\u{0301}\"")
        cache.bind(ownerID: owner)
        for _ in 0..<2 {
            guard case .execute(let ticket?) = cache.admit(a, ownerID: owner, accessLevel: level,
                    localFailureEligible: true, backgroundRevision: background) else {
                Issue.record("first alias refused")
                return
            }
            cache.complete(ticket, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: background)
        }
        guard case .execute = cache.admit(b, ownerID: owner, accessLevel: level,
                    localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("distinct Unicode bytes inherited the previous failure")
            return
        }
    }

    @Test("Cached replay preserves the streak only for its exact live owner, and access change resets")
    func replayIsNotPhysicalProgress() {
        var cache = ToolCallRepeatCache()
        let owner = UUID()
        let a = list(#""/fixture/a""#)
        let b = list(".")
        cache.bind(ownerID: owner)
        cache.record(call: b, result: "old B")
        for _ in 0..<2 {
            guard case .execute(let ticket?) = cache.admit(a, ownerID: owner, accessLevel: level,
                    localFailureEligible: true, backgroundRevision: background) else {
                Issue.record("physical A failed to admit")
                return
            }
            cache.complete(ticket, evidence: .missingQuotedListPath, accessLevel: level, backgroundRevision: background)
            let foreignReplayValid = cache.validateReplayOwner(ownerID: UUID(), accessLevel: level)
            #expect(!foreignReplayValid)
            let currentReplayValid = cache.validateReplayOwner(ownerID: owner, accessLevel: level)
            #expect(currentReplayValid)
            #expect(cache.cachedResult(for: b) == "old B")
        }
        guard case .repeatBlocked = cache.admit(a, ownerID: owner, accessLevel: level,
                    localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("cached B was incorrectly counted as physical progress")
            return
        }
        let updatedAccessReplayValid = cache.validateReplayOwner(ownerID: owner, accessLevel: .editAutomatically)
        #expect(updatedAccessReplayValid)
        #expect(cache.cachedResult(for: b) == "old B")
        guard case .execute = cache.admit(a, ownerID: owner, accessLevel: .editAutomatically,
                    localFailureEligible: true, backgroundRevision: background) else {
            Issue.record("access change did not reset the streak")
            return
        }
    }

    private actor FixtureTransport: ChatTransport {
        private let batches: [[NativeToolCall]]
        private(set) var count = 0

        init(_ batches: [[NativeToolCall]]) { self.batches = batches }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            let index = count
            count += 1
            let calls = index < batches.count ? batches[index] : []
            return AsyncThrowingStream { continuation in
                if calls.isEmpty {
                    continuation.yield(.text("synthetic final answer"))
                    continuation.yield(.finish(reason: "stop"))
                } else {
                    for call in calls { continuation.yield(.toolCall(call)) }
                    continuation.yield(.finish(reason: "tool_calls"))
                }
                continuation.finish()
            }
        }
    }

    private actor FixtureExecutor: TurnToolExecuting {
        private var cache = ToolCallRepeatCache()
        private let owner = UUID()
        private let background = UUID()
        private var didBlock = false
        private(set) var provenanceLookups = 0
        private(set) var physicalFailures = 0
        private(set) var otherReads = 0
        private(set) var cachedReplays = 0

        init() { cache.bind(ownerID: owner) }

        func execute(_ call: WebToolCall) async -> String { await executeOutcome(call).text }

        func executeOutcome(_ call: WebToolCall) async -> TurnToolExecution {
            guard cache.validateReplayOwner(ownerID: owner, accessLevel: .askBeforeChanges) else {
                return .init(text: "fixture-unexpected")
            }
            if let cached = cache.cachedResult(for: call) {
                cachedReplays += 1
                return .init(text: cached + "\n[identical call already executed in this turn — cached result returned, tool not re-run]",
                             cachedReplay: true)
            }
            switch cache.admit(call, ownerID: owner, accessLevel: .askBeforeChanges, localFailureEligible: true, backgroundRevision: background) {
            case .execute(let ticket?):
                physicalFailures += 1
                cache.complete(ticket, evidence: .missingQuotedListPath, accessLevel: .askBeforeChanges, backgroundRevision: background)
                return .init(text: "error: synthetic typed missing directory")
            case .execute(nil):
                otherReads += 1
                cache.record(call: call, result: "synthetic ordinary progress")
                return .init(text: "synthetic ordinary progress")
            case .repeatBlocked(let text):
                didBlock = true
                return .init(text: text, repeatBlocked: true)
            case .stale: return .init(text: "fixture-unexpected")
            }
        }
        func externalSource(of call: WebToolCall) async -> String? {
            provenanceLookups += 1
            // Simulate a changed path observation precisely after a blocked attempt.
            // The engine must not record a source that the host did not read.
            return didBlock && ToolCallRepeatCache.quotedAbsoluteListPath(call) != nil
                ? "fixture-not-read" : nil
        }
    }

    private struct Approve: TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { .allow }
    }

    private actor EventLog {
        private(set) var events: [TurnEvent] = []
        func append(_ event: TurnEvent) { events.append(event) }
    }

    private func native(_ id: String, _ path: String) throws -> NativeToolCall {
        let arguments = try JSONSerialization.data(withJSONObject: ["path": path])
        return NativeToolCall(id: id, name: "list_dir", arguments: String(decoding: arguments, as: UTF8.self))
    }

    @Test("Actual TurnEngine stops repeat-only batch after two physical failures, never mixed progress")
    func engineRepeatOnlyVersusMixed() async throws {
        let a = #""/fixture/a""#
        for mixed in [false, true] {
            let first = try native("a1", a)
            let second = try native("a2", a)
            let last = try native("a3", a)
            let fresh = try native("b1", ".")
            let terminalBatch = mixed ? [last, fresh] : [last]
            let transport = FixtureTransport([[first], [second], terminalBatch])
            let executor = FixtureExecutor()
            let engine = TurnEngine(transport: transport, executor: executor, approvals: Approve())
            let events = EventLog()
            let completion = try await engine.run(TurnRequest(messages: [], model: "synthetic"), maxIterations: 8) {
                await events.append($0)
            }
            let requests = await transport.count
            let failures = await executor.physicalFailures
            let other = await executor.otherReads
            let provenanceLookups = await executor.provenanceLookups
            let trace = await events.events
            #expect(completion == (mixed ? .finalAnswer : .noFinalAnswer))
            #expect(requests == (mixed ? 4 : 3))
            // A parallel new action may legitimately reset the streak before
            // the third A admission in a mixed batch; either order continues.
            #expect(failures == 2 || (mixed && failures == 3))
            #expect(other == (mixed ? 1 : 0))
            #expect(trace.contains(.finished(finishReason: "tool repetition without progress")) == !mixed)
            #expect(!trace.contains(.externalSourceRead(source: "fixture-not-read")))
            if !mixed {
                #expect(provenanceLookups == 2)
                #expect(trace.contains { event in
                    if case .toolFinished(_, let id, let result) = event {
                        return id == "a3" && result.contains("failed twice")
                    }
                    return false
                })
            }
        }
    }
    @Test("Actual engine terminates A/cached-B/A/cached-B/A without new physical progress")
    func engineInterleavedReplay() async throws {
        let a = #""/fixture/a""#
        let firstB = try native("b1", ".")
        let a1 = try native("a1", a)
        let cachedB = try native("b2", ".")
        let a2 = try native("a2", a)
        let cachedAgainB = try native("b3", ".")
        let blockedA = try native("a3", a)
        let transport = FixtureTransport([[firstB], [a1], [cachedB], [a2], [cachedAgainB], [blockedA]])
        let executor = FixtureExecutor()
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Approve())
        let eventLog = EventLog()
        let completion = try await engine.run(TurnRequest(messages: [], model: "synthetic"), maxIterations: 8) {
            await eventLog.append($0)
        }
        let requests = await transport.count
        let physicalFailures = await executor.physicalFailures
        let physicalOther = await executor.otherReads
        let cachedReplays = await executor.cachedReplays
        let events = await eventLog.events
        #expect(completion == .noFinalAnswer)
        #expect(requests == 6)
        #expect(physicalFailures == 2)
        #expect(physicalOther == 1)
        #expect(cachedReplays == 2)
        #expect(events.contains(.finished(finishReason: "tool repetition without progress")))
        #expect(events.contains { event in
            if case .toolFinished(_, let id, let result) = event {
                return id == "a3" && result.contains("failed twice")
            }
            return false
        })
    }

    @Test("A mixed blocked A plus cached B ends, but cached-only batch keeps legacy continuation")
    func engineBlockedAndCachedVersusCachedOnly() async throws {
        let a = #""/fixture/a""#
        for blocked in [false, true] {
            let warm = try native("b1", ".")
            let replay = try native("b2", ".")
            let batches: [[NativeToolCall]]
            if blocked {
                batches = [[warm], [try native("a1", a)], [try native("a2", a)],
                           [try native("a3", a), replay]]
            } else {
                batches = [[warm], [replay]]
            }
            let transport = FixtureTransport(batches)
            let executor = FixtureExecutor()
            let engine = TurnEngine(transport: transport, executor: executor, approvals: Approve())
            let log = EventLog()
            let completion = try await engine.run(TurnRequest(messages: [], model: "synthetic"), maxIterations: 8) {
                await log.append($0)
            }
            let requests = await transport.count
            let failures = await executor.physicalFailures
            let other = await executor.otherReads
            let replays = await executor.cachedReplays
            let events = await log.events
            #expect(completion == (blocked ? .noFinalAnswer : .finalAnswer))
            #expect(requests == (blocked ? 4 : 3))
            #expect(failures == (blocked ? 2 : 0))
            #expect(other == 1)
            #expect(replays == 1)
            #expect(events.contains(.finished(finishReason: "tool repetition without progress")) == blocked)
        }
    }

    @MainActor
    private final class LocalDirectoryPresenter: TurnApprovalPresenter {
        private(set) var requestedApprovals = 0
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            requestedApprovals += approvals.count
        }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { false }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    /// Count the actual FileManager operation at the real executor boundary.
    /// Refuse any attempt outside this new isolated root before doing I/O.
    private final class CountedDirectoryReads: FileManager, @unchecked Sendable {
        private let lock = NSLock()
        private let root: String
        private var listings: [String] = []
        init(root: String) { self.root = root; super.init() }
        override func contentsOfDirectory(atPath path: String) throws -> [String] {
            guard path == root || path.hasPrefix(root + "/") else {
                throw CocoaError(.fileReadNoPermission)
            }
            lock.lock()
            listings.append(path)
            lock.unlock()
            return try super.contentsOfDirectory(atPath: path)
        }
        func snapshot() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return listings
        }
    }

    @Test("Actual local runtime: two missing reads, one typed blocked repeat; fresh owner attempt reports its own zero")
    @MainActor
    func diagnosticCountsActualLocalAttempts() async throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("ordinary-repeat-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let diagnostics = SendableBox<[String]>([])
        let sink = StreamDiagnostics.Sink(isEnabled: { true }, log: { line in diagnostics.mutate { $0.append(line) } })
        var attemptIDs: [UUID] = []
        let session = "SYNTHETIC_OWNER_PRIVATE"
        let user = OrdinaryWireHistory.CurrentUser(sessionID: session, rowID: "SYNTHETIC_USER_PRIVATE",
                                                     content: .init("SYNTHETIC_PROMPT_PRIVATE"))
        for blocked in [true, false] {
            let probe = CountedDirectoryReads(root: root.path)
            let executor = ProjectWebToolExecutor(projectRoot: root.path, fileManager: probe,
                accessLevel: .askBeforeChanges, homeDirectory: root,
                services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
            let phases = TurnPhaseCenter()
            let turn = phases.begin(sessionID: session, assistantID: "SYNTHETIC_ASSISTANT_PRIVATE")
            let presenter = LocalDirectoryPresenter()
            let runtime = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(),
                presenter: presenter, assistantID: "SYNTHETIC_ASSISTANT_PRIVATE", sessionID: session,
                projectRoot: root.path, agentMode: .build, accessLevel: { .askBeforeChanges },
                phases: phases, turn: turn)
            let adapters = runtime.engineAdapters()
            let path = blocked ? "\"" + root.appendingPathComponent("missing").path + "\"" : "."
            let calls = try (1...(blocked ? 3 : 2)).map { try native("call-\($0)", path) }
            let transport = FixtureTransport(calls.map { [$0] })
            let engine = TurnEngine(transport: transport, executor: adapters.executor, approvals: adapters.approvals)
            let attemptID = UUID()
            attemptIDs.append(attemptID)
            let receipts = SendableBox<[OrdinaryWireTurnCapture.Checkpoint]>([])
            let capture = OrdinaryWireTurnCapture(owner: .init(sessionID: session, userID: user.rowID,
                assistantID: "SYNTHETIC_ASSISTANT_PRIVATE", attemptID: attemptID),
                currentUser: user, diagnostics: sink, checkpoint: { checkpoint in
                    receipts.mutate { $0.append(checkpoint) }
                })
            let request = TurnRequest(messages: [.init(role: "user", content: user.content.text)], model: "SYNTHETIC_MODEL")
            let completion = try await engine.run(request, historyCapture: capture) { _ in }
            #expect(completion == (blocked ? .noFinalAnswer : .finalAnswer))
            #expect(await transport.count == 3)
            #expect(presenter.requestedApprovals == 0)
            let actualReads = probe.snapshot()
            #expect(actualReads.count == (blocked ? 2 : 1))
            let expectedPath = executor.url(for: path).path
            #expect(actualReads.allSatisfy { Data($0.utf8) == Data(expectedPath.utf8) })
            let saved = try #require(receipts.value.last)
            #expect(saved.turn.owner.attemptID == attemptID)
            let kinds = saved.turn.events.flatMap { event -> [OrdinaryWireHistory.ResultKind] in
                if case .native(let batch) = event.event { return batch.results.map(\.kind) }
                return []
            }
            #expect(kinds == (blocked ? [.observed, .observed, .repeatBlocked] : [.observed, .cachedReplay]))
            // A duplicate terminal diagnostic emission is idempotently ignored.
            await capture.emitRepeatDiagnostic()
        }
        let lines = diagnostics.value
        #expect(lines == [
            "[ORDINARY_TURN] turn_attempt_id=\(attemptIDs[0].uuidString.lowercased()) · repeat_blocked_count=1",
            "[ORDINARY_TURN] turn_attempt_id=\(attemptIDs[1].uuidString.lowercased()) · repeat_blocked_count=0"
        ])
        #expect(lines.allSatisfy { !$0.contains("PRIVATE") && !$0.contains(root.path) })
    }

}
