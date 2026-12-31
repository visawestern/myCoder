import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Actual intercepted MiMo abort wire; no real endpoint or selected app profile.
@MainActor
@Suite("Captured legacy Serve explicit Stop — exact physical transport")
struct CapturedLegacyServeStopTests {
    @Test("Only the admitted original client can send its one explicit Stop")
    func exactClientAndOneUse() async throws {
        let a = MimoServeURLFixture(status: 200, body: Data())
        let b = MimoServeURLFixture(status: 200, body: Data())
        defer { a.close(); b.close() }
        let original = a.client
        let foreign = b.client
        let center = TurnPhaseCenter()
        let turn = center.begin(sessionID: "owned-chat", assistantID: "reply")
        try #require(center.move(to: .requesting, for: turn))
        try #require(center.bindLegacyServeStopClient(original, for: turn))
        #expect(center.bindLegacyServeStopClient(original, for: turn))
        #expect(!center.bindLegacyServeStopClient(foreign, for: turn))
        let ticket = try #require(center.takeLegacyServeStop(for: turn))
        #expect(center.takeLegacyServeStop(for: turn) == nil)
        #expect(try await center.dispatchLegacyServeStop(ticket) == false) // local Stop not yet committed
        try #require(center.move(to: .cancelled, for: turn))
        try #require(try await center.dispatchLegacyServeStop(ticket))
        #expect(try await center.dispatchLegacyServeStop(ticket) == false)
        #expect(a.requests == [.init(method: "POST", path: "/session/owned-chat/abort")])
        #expect(b.requests.isEmpty)
    }

    @Test("Unbound direct/ACP/unknown and terminal-reserved attempts cannot dispatch a remote abort")
    func noRemoteAbortWithoutAdmission() throws {
        let fake = MimoServeURLFixture(status: 200, body: Data())
        defer { fake.close() }
        let center = TurnPhaseCenter()
        for label in ["openai", "acp", "unadmitted"] {
            let turn = center.begin(sessionID: label, assistantID: "reply")
            try #require(center.move(to: .requesting, for: turn))
            #expect(center.takeLegacyServeStop(for: turn) == nil)
            try #require(center.move(to: .cancelled, for: turn))
            #expect(center.takeLegacyServeStop(for: turn) == nil)
        }
        let turn = center.begin(sessionID: "reserved", assistantID: "reply")
        try #require(center.move(to: .requesting, for: turn))
        try #require(center.bindLegacyServeStopClient(fake.client, for: turn))
        let terminal = try #require(center.reserveOrdinaryTerminal(.completed, for: turn))
        #expect(center.takeLegacyServeStop(for: turn) == nil)
        center.releaseOrdinaryTerminal(terminal)
        try #require(center.move(to: .finished, for: turn))
        #expect(center.takeLegacyServeStop(for: turn) == nil)
        #expect(fake.requests.isEmpty)
    }

    private enum Retirement: CaseIterable, Sendable {
        case sameAssistantRetry, foreignCenter, sessionRemoved, reset
    }

    @Test("Scheduled Stop cannot abort a successor, foreign owner or removed/reset session",
          arguments: Retirement.allCases)
    private func staleTicketHasNoPOST(_ retirement: Retirement) async throws {
        let a = MimoServeURLFixture(status: 200, body: Data())
        let b = MimoServeURLFixture(status: 200, body: Data())
        defer { a.close(); b.close() }
        let center = TurnPhaseCenter()
        let turn = center.begin(sessionID: "same-chat", assistantID: "same-reply")
        try #require(center.move(to: .requesting, for: turn))
        try #require(center.bindLegacyServeStopClient(a.client, for: turn))
        let ticket = try #require(center.takeLegacyServeStop(for: turn))
        try #require(center.move(to: .cancelled, for: turn))
        switch retirement {
        case .sameAssistantRetry:
            let successor = center.begin(sessionID: "same-chat", assistantID: "same-reply", continuing: turn)
            try #require(center.move(to: .requesting, for: successor))
            #expect(center.takeLegacyServeStop(for: successor) == nil)
            try #require(center.bindLegacyServeStopClient(b.client, for: successor))
            #expect(try await center.dispatchLegacyServeStop(ticket) == false)
        case .foreignCenter:
            let foreign = TurnPhaseCenter()
            let successor = foreign.begin(sessionID: "same-chat", assistantID: "same-reply")
            try #require(foreign.bindLegacyServeStopClient(b.client, for: successor))
            try #require(foreign.move(to: .cancelled, for: successor))
            #expect(try await foreign.dispatchLegacyServeStop(ticket) == false)
        case .sessionRemoved:
            center.remove(sessionID: "same-chat")
            #expect(try await center.dispatchLegacyServeStop(ticket) == false)
        case .reset:
            center.reset()
            #expect(try await center.dispatchLegacyServeStop(ticket) == false)
        }
        #expect(a.requests.isEmpty && b.requests.isEmpty)
    }

    @Test("Actual MiMo physical abort gate refuses before URLSession when its host owner revokes")
    func physicalAbortGateRejectsBeforePOST() async throws {
        let fixture = MimoServeURLFixture(status: 200, body: Data())
        defer { fixture.close() }
        do {
            try await fixture.client.abortSession(id: "retired", authorizeDispatch: { throw CancellationError() })
            Issue.record("A revoked physical Stop unexpectedly completed")
        } catch is CancellationError {
            #expect(fixture.requests.isEmpty)
        }
    }
}
