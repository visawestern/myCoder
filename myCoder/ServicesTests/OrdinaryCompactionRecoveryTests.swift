import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Ordinary compaction is one fenced host summary and one exact physical successor")
struct OrdinaryCompactionRecoveryTests {
    private typealias Recovery = OrdinaryCompactionRecovery
    private typealias Summary = OrdinaryCompactionSummary
    private typealias Policy = OrdinaryEstimatedCompactionFallback
    private typealias Classifier = OrdinaryContextOverflowClassifier

    private struct Fixture: Sendable {
        let source: Recovery.Scope
        let request: Policy.Request
        let rawRows: [Data]
        let exactPrefix: Data
    }

    private func fixture(mode: ContextMode = .normal, route: Recovery.RouteKind = .directOpenAICompatible,
                         overflow: Bool = true) throws -> Fixture {
        let owner = Classifier.Owner(chatID: Data("fixture-chat".utf8), turnID: UUID(),
            requestID: UUID(), attemptID: UUID(), routeEpochID: UUID(),
            providerID: Data("fixture-provider".utf8), modelID: Data("fixture-model".utf8))
        let source = Recovery.Scope(mode: mode, routeKind: route, owner: owner, visitID: UUID(),
                                    logicalRequestID: UUID(), historyRevision: Data("complete-history-proof-v1".utf8))
        let call = NativeToolCall(id: "read-first", name: "read", arguments: #"{"path":"test-only"}"#)
        let messages = [
            DirectChatMessage(role: "system", content: "ordinary original"),
            DirectChatMessage(role: "user", content: "old human task"),
            DirectChatMessage(role: "assistant", content: "", toolCalls: [call]),
            DirectChatMessage(role: "tool", content: "confirmed result " + String(repeating: "old", count: 500),
                              toolCallID: call.id),
            DirectChatMessage(role: "assistant", content: "old reply " + String(repeating: "x", count: 600)),
            DirectChatMessage(role: "user", content: "latest raw question"),
            DirectChatMessage(role: "assistant", content: "latest raw answer"),
            DirectChatMessage(role: "user", content: "live human request")
        ]
        let schema = ToolSchema(name: "read", description: "fixture", parameters: [:])
        let body = try DirectChatClient.requestBody(model: "fixture-model", messages: messages,
            parameters: .init(maxTokens: 100), stream: true, tools: [schema]).encoded()
        let wire = try #require(JSONValue.parsedIfJSON(body)?["messages"]?.arrayValue)
        let prefix = try JSONValue.array(Array(wire[1..<5])).encoded()
        let raw = try wire.map { try $0.encoded() }
        let layout = Policy.Layout(leadingMessageCount: 1, priorGroups: [
            .init(id: Data("old-group".utf8), messageCount: 4, state: .completed),
            .init(id: Data("latest-group".utf8), messageCount: 2, state: .completed)
        ], trailingMessageCount: 1)
        let rejection = Classifier.Observation.httpResponse(.init(owner: owner,
            api: .openAICompatibleChatCompletions, status: 400,
            body: .complete(Data(#"{"error":{"code":"context_length_exceeded"}}"#.utf8)),
            payloadState: .noAcceptedModelPayload))
        let receipt = try #require(Classifier.classify(rejection, currentOwner: owner))
        let trigger: Policy.Trigger = overflow ? .providerOverflow(receipt: receipt, rejectedBody: body) : .preflight
        let request = Policy.Request(owner: owner, encodedBody: body, layout: layout,
            limits: .init(maximumSourceBytes: 16_384, maximumSummaryMessageBytes: 1024),
            trigger: trigger)
        return Fixture(source: source, request: request, rawRows: raw, exactPrefix: prefix)
    }

    private enum SummaryBehavior: Equatable {
        case valid, wrongBodyBeforePost, wrongReceipt, incomplete, blank, tooBig,
             staleBeforePost, staleAfterPost, historyChangedAfterPost, failed, cancelled,
             noClaim, doubleClaim, waitUntilCancelled
    }

    private enum RetryBehavior: Equatable {
        case accepted, rejected, failed, cancelled, wrongBodyBeforePost, wrongReceipt,
             staleBeforePost, noClaim, doubleClaim
    }

    private enum FixtureError: Error { case failed }

    @MainActor
    private final class Harness {
        var current: Recovery.Scope?
        let rawRows: [Data]
        var summaryBehavior: SummaryBehavior = .valid
        var retryBehavior: RetryBehavior = .accepted
        var refuseAdvance = false
        var summaryCommands: [Summary.Command] = []
        var retryCommands: [Recovery.RetryCommand] = []
        var summaryPosts: [Data] = []
        var retryPosts: [Data] = []
        var advanceCalls = 0
        var savedSummaryPermit: OrdinaryCompactionPostPermit?
        var savedRetryPermit: OrdinaryCompactionPostPermit?

        init(_ fixture: Fixture) {
            current = fixture.source
            rawRows = fixture.rawRows
        }

        func changeVisit(_ source: Recovery.Scope) {
            current = .init(mode: source.mode, routeKind: source.routeKind, owner: source.owner, visitID: UUID(),
                            logicalRequestID: source.logicalRequestID, historyRevision: source.historyRevision)
        }

        func changeHistory(_ source: Recovery.Scope) {
            current = .init(mode: source.mode, routeKind: source.routeKind, owner: source.owner, visitID: source.visitID,
                            logicalRequestID: source.logicalRequestID, historyRevision: Data("changed".utf8))
        }

        func advance(_ from: Recovery.Scope, _ to: Recovery.Scope) -> Bool {
            advanceCalls += 1
            guard !refuseAdvance, current == from else { return false }
            current = to
            return true
        }

        private static func verifiedFixtureTerminal(_ text: String) throws -> OrdinaryCompactionVerifiedTerminal {
            let body = try JSONValue.object(["choices": [["message": ["role":"assistant","content":.string(text)],
                                                            "finish_reason":"stop"]]]).encoded()
            return try #require(OrdinaryCompactionTerminalVerifier.verifyCompletion(body: body, status: 200,
                finishReason: "stop", text: text, nativeCalls: [], nativeProgress: false))
        }

        func summary(_ command: Summary.Command, permit: OrdinaryCompactionPostPermit) async throws -> Summary.Reply {
            summaryCommands.append(command)
            savedSummaryPermit = permit
            if summaryBehavior == .staleBeforePost { changeVisit(command.source) }
            if summaryBehavior == .wrongBodyBeforePost { try permit.claim(actualBody: Data("wrong".utf8)) }
            if summaryBehavior != .noClaim {
                try permit.authorize()
                try permit.claim(actualBody: command.expectedBody)
                summaryPosts.append(command.expectedBody)
            }
            if summaryBehavior == .doubleClaim {
                #expect(throws: OrdinaryCompactionPostPermit.PermitFailure.alreadyClaimed) {
                    try permit.claim(actualBody: command.expectedBody)
                }
            }
            if summaryBehavior == .waitUntilCancelled {
                try await Task.sleep(for: .seconds(30))
            }
            if summaryBehavior == .staleAfterPost { changeVisit(command.source) }
            if summaryBehavior == .historyChangedAfterPost { changeHistory(command.source) }
            if summaryBehavior == .failed { throw FixtureError.failed }
            if summaryBehavior == .cancelled { throw CancellationError() }
            let completion: Summary.Completion
            switch summaryBehavior {
            case .incomplete: completion = .unusable
            case .blank: completion = .stopped(" \n ")
            case .tooBig: completion = .stopped(String(repeating: "x", count: 2049))
            default: completion = .stopped("Confirmed read result; continue without repeating the read.")
            }
            if permit.wasClaimed, case .stopped(let text) = completion,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // This fixture uses the real strict verifier on synthetic response bytes.
                try permit.confirmVerifiedResponse(Self.verifiedFixtureTerminal(text))
            }
            let body = summaryBehavior == .wrongReceipt ? Data("wrong".utf8) : command.expectedBody
            return .init(source: command.source, commandID: command.commandID,
                         postedBody: body, completion: completion)
        }

        func retry(_ command: Recovery.RetryCommand,
                   permit: OrdinaryCompactionPostPermit) async throws -> Recovery.RetryReply {
            retryCommands.append(command)
            savedRetryPermit = permit
            if retryBehavior == .staleBeforePost { changeVisit(command.successor) }
            if retryBehavior == .wrongBodyBeforePost { try permit.claim(actualBody: Data("wrong".utf8)) }
            if retryBehavior != .noClaim {
                try permit.authorize()
                try permit.claim(actualBody: command.expectedBody)
                retryPosts.append(command.expectedBody)
            }
            if retryBehavior == .doubleClaim {
                #expect(throws: OrdinaryCompactionPostPermit.PermitFailure.alreadyClaimed) {
                    try permit.claim(actualBody: command.expectedBody)
                }
            }
            let status: Recovery.RetryStatus
            switch retryBehavior {
            case .rejected: status = .rejected
            case .failed: status = .failed
            case .cancelled: status = .cancelled
            default: status = .accepted
            }
            if permit.wasClaimed, status == .accepted {
                try permit.confirmVerifiedResponse(Self.verifiedFixtureTerminal("Synthetic accepted successor"))
            }
            let body = retryBehavior == .wrongReceipt ? Data("wrong".utf8) : command.expectedBody
            return .init(successor: command.successor, postedBody: body, status: status)
        }
    }

    private var summaries: Summary.Limits {
        .init(maximumEncodedRequestBytes: 65_536, maxOutputTokens: 128, maximumReturnedTextBytes: 2048)
    }

    private func run(_ fixture: Fixture, _ harness: Harness, budget: Recovery.AttemptBudget,
                     limits: Summary.Limits? = nil, journal: Recovery.JournalHooks? = nil) async -> Recovery.Outcome {
        await Recovery.run(request: fixture.request, source: fixture.source, budget: budget,
            summaryLimits: limits ?? summaries, currentScope: { harness.current },
            advance: { from, to in harness.advance(from, to) },
            summarize: { command, permit in try await harness.summary(command, permit: permit) },
            retry: { command, permit in try await harness.retry(command, permit: permit) }, journal: journal)
    }

    @Test("Actual request builder yields one no-tool host summary and one smaller successor with the raw suffix")
    func exactBoundedSuccessor() async throws {
        let fixture = try self.fixture()
        let harness = Harness(fixture)
        harness.summaryBehavior = .doubleClaim
        harness.retryBehavior = .doubleClaim
        let budget = Recovery.AttemptBudget(source: fixture.source)
        let outcome = await run(fixture, harness, budget: budget)
        guard case .successorAccepted(let receipt) = outcome else {
            Issue.record("Expected one accepted physical successor")
            return
        }
        #expect(harness.summaryCommands.count == 1 && harness.summaryPosts.count == 1)
        #expect(harness.retryCommands.count == 1 && harness.retryPosts.count == 1)
        #expect(harness.advanceCalls == 1 && budget.wasConsumed)
        #expect(harness.rawRows == fixture.rawRows)
        let summary = try #require(harness.summaryCommands.first)
        let body = try #require(JSONValue.parsedIfJSON(summary.expectedBody))
        #expect(body["tools"] == nil && body["tool_choice"] == nil && body["stream"] == .bool(false))
        #expect(body["max_tokens"] == .number(128))
        #expect(body["model"] == .string("fixture-model"))
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages.count == 2 && messages.first?["role"] == .string("system"))
        let object = try #require(body.objectValue)
        #expect(Set(object.keys) == Set(["model", "messages", "stream", "max_tokens"]))
        #expect(messages.first?["content"] == .string(OrdinaryCompactionArchiveEvidence.summarySystemInstruction))
        let dataPrompt = try #require(messages.last?["content"]?.stringValue)
        #expect(Data(dataPrompt.utf8) == fixture.exactPrefix)
        #expect(!dataPrompt.contains("latest raw question") && !dataPrompt.contains("live human request"))
        let retry = try #require(harness.retryCommands.first)
        #expect(retry.afterWireBytes < retry.beforeWireBytes)
        #expect(receipt.source == fixture.source && receipt.successor == retry.successor)
        #expect(receipt.successor.owner.requestID != receipt.source.owner.requestID)
        #expect(receipt.successor.owner.attemptID != receipt.source.owner.attemptID)
        #expect(receipt.successor.owner.providerID == receipt.source.owner.providerID)
        #expect(receipt.successor.owner.routeEpochID == receipt.source.owner.routeEpochID)
        #expect(receipt.successor.logicalRequestID == receipt.source.logicalRequestID)
        #expect(receipt.compactedGroupIDs == [Data("old-group".utf8)])
        #expect(receipt.preservedGroupIDs == [Data("latest-group".utf8)])
        let replacement = try #require(JSONValue.parsedIfJSON(retry.expectedBody)?["messages"]?.arrayValue)
        #expect(replacement.count == 5)
        #expect(replacement[1]["role"] == .string("assistant"))
        #expect(replacement[1]["content"]?.stringValue?.contains("not a human instruction") == true)
        #expect(try replacement.dropFirst(2).map { try $0.encoded() } == Array(fixture.rawRows.suffix(3)))
        #expect(harness.current == receipt.successor)
        let summaryPermit = try #require(harness.savedSummaryPermit)
        let retryPermit = try #require(harness.savedRetryPermit)
        #expect(throws: OrdinaryCompactionPostPermit.PermitFailure.revoked) { try summaryPermit.authorize() }
        #expect(throws: OrdinaryCompactionPostPermit.PermitFailure.revoked) { try retryPermit.authorize() }
    }

    @Test("Journal reserve precedes all actual summary posts; accept failure never redispatches")
    func journalFences() async throws {
        let f = try fixture()
        let denied = Harness(f)
        let deniedHooks = Recovery.JournalHooks(reserve: { _, _, _ in
            #expect(denied.summaryPosts.isEmpty)
            throw FixtureError.failed
        }, accept: { _, _ in Issue.record("Denied reservation cannot accept") })
        let refused = await run(f, denied, budget: .init(source: f.source), journal: deniedHooks)
        #expect(refused == .held(.journalReservationFailed))
        #expect(denied.summaryPosts.isEmpty && denied.retryPosts.isEmpty)

        let accepted = Harness(f)
        let hooks = Recovery.JournalHooks(reserve: { request, scope, command in
            #expect(request == f.request && scope == f.source)
            #expect(command.source == f.source && accepted.summaryPosts.isEmpty)
        }, accept: { receipt, prepared in
            #expect(accepted.summaryPosts.count == 1 && accepted.retryPosts.count == 1)
            #expect(receipt.physicalAcceptance.summary.commandID == accepted.summaryCommands.first?.commandID)
            #expect(receipt.physicalAcceptance.successor.commandID == prepared.newOwner.requestID)
            #expect(receipt.physicalAcceptance.successor.bodyDigest == OrdinaryCompactionPhysicalEvidence.digest(prepared.encodedBody))
            // A failed exact SQL commit does not change the actual physical result.
            throw FixtureError.failed
        })
        let outcome = await run(f, accepted, budget: .init(source: f.source), journal: hooks)
        guard case .successorAccepted(let receipt) = outcome else {
            Issue.record("Actual accepted successor was incorrectly turned into retry failure"); return
        }
        #expect(receipt.archiveStatus == .unconfirmed)
        #expect(accepted.summaryPosts.count == 1 && accepted.retryPosts.count == 1)
    }

    @Test("Unknown preflight, point and orchestrator modes make no new requests")
    func noOrdinaryAdmission() async throws {
        for mode in [ContextMode.pointContext, .orchestrator] {
            let fixture = try self.fixture(mode: mode)
            let harness = Harness(fixture)
            let budget = Recovery.AttemptBudget(source: fixture.source)
            #expect(await run(fixture, harness, budget: budget) == .notApplicable)
            #expect(!budget.wasConsumed && harness.summaryCommands.isEmpty && harness.retryCommands.isEmpty)
        }
        let server = try self.fixture(route: .unsupported)
        let serverHarness = Harness(server)
        let serverBudget = Recovery.AttemptBudget(source: server.source)
        #expect(await run(server, serverHarness, budget: serverBudget) == .notApplicable)
        #expect(!serverBudget.wasConsumed && serverHarness.summaryCommands.isEmpty && serverHarness.retryCommands.isEmpty)
        let fixture = try self.fixture(overflow: false)
        let harness = Harness(fixture)
        let budget = Recovery.AttemptBudget(source: fixture.source)
        #expect(await run(fixture, harness, budget: budget) == .unchanged(.unknown))
        #expect(!budget.wasConsumed && harness.summaryCommands.isEmpty && harness.retryCommands.isEmpty)
        harness.changeVisit(fixture.source)
        #expect(await run(fixture, harness, budget: budget) == .held(.ownerChanged))
        #expect(harness.advanceCalls == 0 && harness.rawRows == fixture.rawRows)
    }

    @Test("Summary body bound covers entire encoded request, not merely source string")
    func summaryBoundFailsBeforeAnyPost() async throws {
        let fixture = try self.fixture()
        let harness = Harness(fixture)
        let budget = Recovery.AttemptBudget(source: fixture.source)
        let limit = Summary.Limits(maximumEncodedRequestBytes: fixture.exactPrefix.count, maxOutputTokens: 128)
        #expect(await run(fixture, harness, budget: budget, limits: limit) == .held(.summaryRequestOutsideBounds))
        #expect(harness.summaryCommands.isEmpty && harness.retryCommands.isEmpty && !budget.wasConsumed)
    }

    @Test("Unusable, incorrect, cancelled or missing summary receipts cannot dispatch the successor")
    func summaryFailuresHoldRawHistory() async throws {
        let variants: [(SummaryBehavior, Recovery.Outcome)] = [
            (.incomplete, .held(.summaryIncomplete)), (.blank, .held(.summaryIncomplete)),
            (.tooBig, .held(.summaryIncomplete)), (.wrongReceipt, .held(.summaryReceiptMismatch)),
            (.wrongBodyBeforePost, .held(.summaryReceiptMismatch)), (.noClaim, .held(.summaryReceiptMismatch)),
            (.failed, .held(.summaryFailed)), (.cancelled, .cancelled)
        ]
        for (behavior, expected) in variants {
            let fixture = try self.fixture()
            let harness = Harness(fixture)
            harness.summaryBehavior = behavior
            let budget = Recovery.AttemptBudget(source: fixture.source)
            #expect(await run(fixture, harness, budget: budget) == expected)
            #expect(budget.wasConsumed && harness.advanceCalls == 0 && harness.retryCommands.isEmpty)
            #expect(harness.rawRows == fixture.rawRows)
            harness.summaryBehavior = .valid
            #expect(await run(fixture, harness, budget: budget) == .held(.compactionAlreadyAttempted))
            #expect(harness.summaryCommands.count == 1)
        }
    }

    @Test("A→B→A visit or changed complete history during summary refuses retry and new data")
    func staleSummaryFence() async throws {
        for behavior in [SummaryBehavior.staleBeforePost, .staleAfterPost, .historyChangedAfterPost] {
            let fixture = try self.fixture()
            let harness = Harness(fixture)
            harness.summaryBehavior = behavior
            let budget = Recovery.AttemptBudget(source: fixture.source)
            #expect(await run(fixture, harness, budget: budget) == .held(.ownerChanged))
            #expect(harness.summaryPosts.count == (behavior == .staleBeforePost ? 0 : 1))
            #expect(harness.advanceCalls == 0 && harness.retryCommands.isEmpty)
            #expect(harness.rawRows == fixture.rawRows)
        }
    }

    @Test("Concurrent attempts share one logical budget and actual Task cancellation stops retry")
    func concurrentBudgetAndTaskCancellation() async throws {
        let fixture = try self.fixture()
        let harness = Harness(fixture)
        harness.summaryBehavior = .waitUntilCancelled
        let budget = Recovery.AttemptBudget(source: fixture.source)
        let first = Task { @MainActor in await self.run(fixture, harness, budget: budget) }
        defer { first.cancel() }
        for _ in 0..<100 {
            if harness.summaryPosts.count == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(harness.summaryPosts.count == 1)
        #expect(await run(fixture, harness, budget: budget) == .held(.compactionAlreadyAttempted))
        first.cancel()
        #expect(await first.value == .cancelled)
        #expect(harness.summaryCommands.count == 1 && harness.retryCommands.isEmpty && harness.advanceCalls == 0)
        #expect(harness.rawRows == fixture.rawRows)
    }

    @Test("A denied transient CAS prevents successor admission")
    func compareAndSwapFailure() async throws {
        let fixture = try self.fixture()
        let harness = Harness(fixture)
        harness.refuseAdvance = true
        let budget = Recovery.AttemptBudget(source: fixture.source)
        #expect(await run(fixture, harness, budget: budget) == .held(.successorNotAdmitted))
        #expect(harness.summaryPosts.count == 1 && harness.advanceCalls == 1 && harness.retryCommands.isEmpty)
        #expect(harness.current == fixture.source && harness.rawRows == fixture.rawRows)
    }

    @Test("Rejected, stale, wrong-byte or failed successor results do not reenter compaction")
    func successorFailureIsTerminalForThisBudget() async throws {
        let variants: [(RetryBehavior, Recovery.Outcome)] = [
            (.rejected, .held(.successorRejected)), (.failed, .held(.successorFailed)),
            (.wrongBodyBeforePost, .held(.retryReceiptMismatch)), (.wrongReceipt, .held(.retryReceiptMismatch)),
            (.noClaim, .held(.retryReceiptMismatch)), (.staleBeforePost, .held(.ownerChanged)), (.cancelled, .cancelled)
        ]
        for (behavior, expected) in variants {
            let fixture = try self.fixture()
            let harness = Harness(fixture)
            harness.retryBehavior = behavior
            let budget = Recovery.AttemptBudget(source: fixture.source)
            #expect(await run(fixture, harness, budget: budget) == expected)
            #expect(harness.summaryPosts.count == 1 && harness.retryCommands.count == 1 && budget.wasConsumed)
            #expect(harness.retryPosts.count <= 1 && harness.rawRows == fixture.rawRows)
            // Even if the original source becomes the caller again, its
            // logical request's attempt budget has already been consumed.
            harness.current = fixture.source
            #expect(await run(fixture, harness, budget: budget) == .held(.compactionAlreadyAttempted))
            #expect(harness.summaryCommands.count == 1 && harness.retryCommands.count == 1)
        }
    }

    @Test("The direct summary bridge needs real clean stop without tool fragments, provider failure or length")
    func directSummaryTerminalEvidence() async throws {
        let fixture = try self.fixture()
        let harness = Harness(fixture)
        let budget = Recovery.AttemptBudget(source: fixture.source)
        _ = await run(fixture, harness, budget: budget)
        let command = try #require(harness.summaryCommands.first)
        let good = DirectChatResult(content: "done", finishReason: "stop", wireEvidence: .cleanTerminal)
        #expect(Summary.Reply.fromDirectResult(good, command: command, postedBody: command.expectedBody).completion
                == .stopped("done"))
        let incomplete = [
            DirectChatResult(content: "partial", finishReason: "length", wireEvidence: .cleanTerminal),
            DirectChatResult(content: "partial", finishReason: nil, wireEvidence: .cleanTerminal),
            DirectChatResult(content: "partial", finishReason: "stop", wireEvidence: .unverified),
            DirectChatResult(content: "unusable", finishReason: "stop", wireEvidence: .cleanTerminal,
                             nativeToolProgressObserved: true),
            DirectChatResult(content: "unusable", finishReason: "stop",
                             toolCalls: [.init(id: "t", name: "read")], wireEvidence: .cleanTerminal)
        ]
        for result in incomplete {
            #expect(Summary.Reply.fromDirectResult(result, command: command, postedBody: command.expectedBody).completion
                    == .unusable)
        }
    }
}
