import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

private enum PhaseTransportFailure: Error {
    case disconnected
}

private struct PhaseFixtureTransport: ChatTransport {
    let events: [TransportEvent]
    var disconnect = false

    func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish(throwing: disconnect ? PhaseTransportFailure.disconnected : nil)
        }
    }
}

private struct NoToolCalls: TurnToolExecuting {
    func execute(_ call: WebToolCall) async -> String {
        Issue.record("The plain-text phase fixture must never execute a tool.")
        return ""
    }
}

private struct NoToolApprovals: TurnApprovalGate {
    func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
        Issue.record("The plain-text phase fixture must never seek permission.")
        return .deny(reason: "phase fixture does not run tools")
    }
}

@MainActor
@Suite("Direct lifecycle through the engine callback")
struct DirectTurnPhaseIntegrationTests {
    @Test func retryFinishAndStreamingProjectFromOneOwner() async throws {
        let center = TurnPhaseCenter()
        let turn = center.begin(sessionID: "synthetic", assistantID: "answer")
        #expect(center.phase(for: "synthetic") == .preparing)
        let due = Date(timeIntervalSince1970: 1_200)
        let bytes = Date(timeIntervalSince1970: 1_203)
        let engine = TurnEngine(
            transport: PhaseFixtureTransport(events: [
                .notice("checking quota"), .requestStarted, .retryWaiting(attempt: 2, until: due), .notice("mock countdown"),
                .requestStarted, .text("Текст 🐾"), .finish(reason: "stop")
            ]), executor: NoToolCalls(), approvals: NoToolApprovals())
        let trace = PhaseTrace()
        try await engine.run(TurnRequest(messages: [], model: "fixture"), maxIterations: 1) { event in
            await trace.record(event, in: center, turn: turn, now: bytes)
        }
        #expect(trace.answers == ["Текст 🐾"])
        let firstPost = try #require(trace.events.firstIndex(of: .requestStarted))
        #expect(firstPost > 0)
        #expect(trace.phases.prefix(firstPost).allSatisfy { $0 == .preparing })
        #expect(trace.phases[firstPost] == .requesting)
        #expect(trace.events.contains(.retryWaiting(attempt: 2, until: due)))
        #expect(trace.phases.contains(.retrying(attempt: 2, at: due)))
        #expect(trace.phases.contains(.streaming(lastByteAt: bytes)))
        #expect(center.phase(for: "synthetic") == .finished)
        #expect(!center.hasActiveTurn && center.label(for: "synthetic") == nil)
    }

    @Test func replacementDuringCallbackRejectsTrailingEvents() async throws {
        let center = TurnPhaseCenter()
        let start = center.begin(sessionID: "synthetic", assistantID: "answer")
        #expect(center.move(to: .requesting, for: start))
        let engine = TurnEngine(
            transport: PhaseFixtureTransport(events: [
                .text("kept"), .text("late but buffered"), .finish(reason: "stop")
            ]), executor: NoToolCalls(), approvals: NoToolApprovals())
        let trace = PhaseTrace()
        try await engine.run(TurnRequest(messages: [], model: "fixture"), maxIterations: 1) { event in
            await trace.replaceAfterFirstChunk(event, in: center, turn: start)
        }
        #expect(trace.answers == ["kept"])
        #expect(trace.rejected.contains(.text("late but buffered")))
        #expect(trace.rejected.contains(.finished(finishReason: "stop")))
        let replacement = try #require(trace.replacement)
        #expect(replacement != start && replacement.assistantID == start.assistantID)
        #expect(center.isActive(replacement) && !center.isActive(start))
        #expect(center.phase(for: "synthetic") == .requesting)
    }

    @Test func disconnectedTransportCannotBeFinalizedAsASuccess() async throws {
        let center = TurnPhaseCenter()
        let turn = center.begin(sessionID: "synthetic", assistantID: "answer")
        #expect(center.move(to: .requesting, for: turn))
        let engine = TurnEngine(
            transport: PhaseFixtureTransport(events: [.text("before disconnect")], disconnect: true),
            executor: NoToolCalls(), approvals: NoToolApprovals())
        let trace = PhaseTrace()
        do {
            try await engine.run(TurnRequest(messages: [], model: "fixture"), maxIterations: 1) { event in
                await trace.record(event, in: center, turn: turn)
            }
            Issue.record("Expected a controlled fixture disconnect.")
        } catch PhaseTransportFailure.disconnected {
            #expect(center.move(to: .failed(reason: "fixture disconnect"), for: turn))
        }
        #expect(trace.answers == ["before disconnect"])
        #expect(!center.move(to: .finished, for: turn))
        #expect(center.phase(for: "synthetic") == .failed(reason: "fixture disconnect"))
    }
}

@MainActor
private final class PhaseTrace {
    var answers: [String] = []
    var events: [TurnEvent] = []
    var phases: [TurnPhase] = []
    var rejected: [TurnEvent] = []
    var replacement: TurnPhaseCenter.Turn?

    func record(
        _ event: TurnEvent, in center: TurnPhaseCenter, turn: TurnPhaseCenter.Turn, now: Date = Date()
    ) {
        guard center.receive(event, for: turn, now: now) else {
            rejected.append(event)
            return
        }
        events.append(event)
        if let phase = center.phase(for: turn.sessionID) { phases.append(phase) }
        if case .text(let text) = event { answers.append(text) }
    }

    func replaceAfterFirstChunk(_ event: TurnEvent, in center: TurnPhaseCenter, turn: TurnPhaseCenter.Turn) {
        record(event, in: center, turn: turn)
        if case .text = event, replacement == nil {
            #expect(center.move(to: .cancelled, for: turn))
            replacement = center.begin(sessionID: turn.sessionID, assistantID: turn.assistantID)
            if let replacement { #expect(center.move(to: .requesting, for: replacement)) }
        }
    }
}
