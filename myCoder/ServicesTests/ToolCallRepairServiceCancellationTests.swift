import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Stop suppresses a secondary tool-call repair")
struct ToolCallRepairServiceCancellationTests {
    enum StopAt: Sendable {
        case internalRepair, roleSelection, roleTrace, never
    }

    private final class Record: Sendable {
        let internalRequests = Mutex(0)
        let roleLookups = Mutex(0)
        let console = Mutex<[String]>([])
        let journal = Mutex<[String]>([])
    }

    @Test("No role request or journal after Stop; the running turn still falls back",
          arguments: [StopAt.internalRepair, .roleSelection, .roleTrace, .never])
    func stopsBeforeDispatch(stop: StopAt) async {
        let record = Record()
        let stats = ToolCallRepairStats()
        let session = "fixture-session"
        let assignment = ModelAssignment(providerID: "fixture", modelID: "role-model")
        let context = ToolCallRepairContext(
            sessionID: session, model: "working-model", turnID: "fixture-turn", language: .english, stats: stats,
            log: { line in
                record.console.withLock { $0.append(line) }
                if stop == .roleTrace, line.contains("repair started: Tool calls role") {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            })
        let service = ToolCallRepairService(roleTarget: {
            record.roleLookups.withLock { $0 += 1 }
            if stop == .roleSelection { withUnsafeCurrentTask { $0?.cancel() } }
            // This invalid IPv6 literal never reaches URLSession, even on the unfixed path.
            return ToolCallRoleTarget(assignment: assignment, baseURL: "http://[broken", apiKey: nil, model: "role-model")
        }, journal: { entry in
            record.journal.withLock { $0.append(entry.sessionID ?? "") }
        }, context: context)

        let fence = String(repeating: "\u{0060}", count: 3)
        let response = fence + "tool\n" + #"{"input":"list_dir","params":{"path":"."}}"# + "\n" + fence
        let task = Task {
            await service.repair(response: response, finishReason: "stop", conversation: []) { _ in
                record.internalRequests.withLock { $0 += 1 }
                if stop == .internalRepair { withUnsafeCurrentTask { $0?.cancel() } }
                return "NONE"
            }
        }
        let result = await task.value
        #expect(result.calls.isEmpty && !result.timedOut)
        #expect(record.internalRequests.withLock { $0 } == 1)
        #expect(record.roleLookups.withLock { $0 } == (stop == .internalRepair ? 0 : 1))
        #expect(record.journal.withLock { $0 } == (stop == .never ? [session] : []))
        let lines = record.console.withLock { $0 }
        #expect(lines.count == ((stop == .roleTrace || stop == .never) ? 4 : 2))
        #expect(lines.first?.contains("repair started: internal model") == true)
    }
}
