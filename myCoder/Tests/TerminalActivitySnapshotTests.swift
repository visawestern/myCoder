import Foundation
import Testing
@testable import MyCoderUI

@MainActor
@Suite("Right terminal displays only the latest snapshot of its own chat visit")
struct TerminalActivitySnapshotTests {
    @Test("A → B hides A immediately, even before B requests any rows")
    func switchingChatClearsTheDisplayWithoutWaiting() throws {
        let records = SessionRecordsState()
        let workspaceVisit = UUID()
        _ = records.select(ChatSession(id: "a"))
        let first = try #require(scope(records, workspaceVisit: workspaceVisit))
        let request = TerminalActivityRead(scope: first)
        let aRows = [row("a-1", in: "a"), row("a-2", in: "a")]
        let snapshot = try #require(request.delivered(aRows, latest: request, liveScope: first))
        #expect(snapshot.visibleTasks(in: first) == aRows)

        _ = records.select(ChatSession(id: "b"))
        let second = try #require(scope(records, workspaceVisit: workspaceVisit))
        #expect(snapshot.visibleTasks(in: second).isEmpty)
        #expect(request.delivered(aRows, latest: request, liveScope: second) == nil)

        _ = records.select(nil)
        #expect(snapshot.visibleTasks(in: scope(records, workspaceVisit: workspaceVisit)).isEmpty)
    }

    @Test("A late first visit never replaces the return visit to the same session")
    func roundTripRejectsThePriorVisit() throws {
        let records = SessionRecordsState()
        let workspaceVisit = UUID()
        let a = ChatSession(id: "a")
        _ = records.select(a)
        let first = try #require(scope(records, workspaceVisit: workspaceVisit))
        let request = TerminalActivityRead(scope: first)
        let aRows = [row("a-first", in: "a")]
        let snapshot = try #require(request.delivered(aRows, latest: request, liveScope: first))
        _ = records.select(ChatSession(id: "b"))
        _ = records.select(a)
        let returned = try #require(scope(records, workspaceVisit: workspaceVisit))

        #expect(first.sessionID == returned.sessionID)
        #expect(first.selectionEpoch != returned.selectionEpoch)
        #expect(snapshot.visibleTasks(in: returned).isEmpty)
        #expect(request.delivered(aRows, latest: request, liveScope: returned) == nil)
        let freshRequest = TerminalActivityRead(scope: returned)
        let freshRows = [row("a-returned", in: "a")]
        let fresh = try #require(freshRequest.delivered(freshRows, latest: freshRequest, liveScope: returned))
        #expect(fresh.visibleTasks(in: returned) == freshRows)
    }

    @Test("Responses arriving out of request order cannot resurrect a completed row")
    func requestIdentityRejectsAnOlderRead() throws {
        let records = SessionRecordsState()
        _ = records.select(ChatSession(id: "a"))
        let owner = try #require(scope(records, workspaceVisit: UUID()))
        let old = TerminalActivityRead(scope: owner)
        let current = TerminalActivityRead(scope: owner)
        let empty = try #require(current.delivered([], latest: current, liveScope: owner))

        #expect(empty.visibleTasks(in: owner).isEmpty)
        #expect(old.delivered([row("a-old", in: "a")], latest: current, liveScope: owner) == nil)
        #expect(current.delivered([], latest: current, liveScope: owner) == empty)
        // Dismount invalidates latestRead without accessing the command center.
        #expect(current.delivered([], latest: nil, liveScope: owner) == nil)
    }

    @Test("Same IDs in another window, project visit, or rebound directory are not the same owner")
    func collidingOtherOwnersNeverSeeRows() throws {
        let records = SessionRecordsState()
        let other = SessionRecordsState()
        let workspaceVisit = UUID()
        let selected = ChatSession(id: "same", directory: "/synthetic/one")
        _ = records.select(selected)
        _ = other.select(selected)
        let original = try #require(scope(records, workspaceVisit: workspaceVisit))
        let sibling = try #require(scope(other, workspaceVisit: workspaceVisit))
        let changedProject = try #require(scope(records, workspaceVisit: UUID()))
        let request = TerminalActivityRead(scope: original)
        let rows = [row("only-original", in: "same")]
        let snapshot = try #require(request.delivered(rows, latest: request, liveScope: original))

        records.update(id: selected.id) { $0.directory = "/synthetic/two" }
        let rebound = try #require(scope(records, workspaceVisit: workspaceVisit))
        #expect(rebound.selectionEpoch == original.selectionEpoch)
        for current in [sibling, changedProject, rebound] {
            #expect(snapshot.visibleTasks(in: current).isEmpty)
            #expect(request.delivered(rows, latest: request, liveScope: current) == nil)
        }
        #expect(snapshot.visibleTasks(in: original) == rows)
    }

    private func scope(_ records: SessionRecordsState, workspaceVisit: UUID) -> TerminalActivityScope? {
        guard let session = records.selected else { return nil }
        return TerminalActivityScope(owner: ObjectIdentifier(records), sessionID: session.id,
                                     sessionDirectory: session.directory, selectionEpoch: records.selectionEpoch,
                                     workspaceVisit: workspaceVisit)
    }

    private func row(_ id: String, in sessionID: String) -> BackgroundCommandTask {
        BackgroundCommandTask(id: id, command: "synthetic display only",
                              workingDirectory: "/synthetic", sessionID: sessionID)
    }
}
