import Testing
import MyCoderCore
import MyCoderServices

@Suite("Approval policy for a background capture read")
struct UntrustedBackgroundReadPolicyTests {
    @Test("A capture read is still allowed; a later file change needs a verdict",
          arguments: [AccessLevel.editAutomatically, .fullAccess])
    func captureReadDoesNotApproveWriting(level: AccessLevel) throws {
        let wait = WebToolCall(name: "await_background", arguments: ["task_id": "fixture-job"])
        let read = WebToolCall(name: "read_file", arguments: ["path": "summary.txt"])
        let write = WebToolCall(name: "write_file", arguments: ["path": "summary.txt", "content": "fixture summary"])
        let turn = TurnUntrustedSources()
        #expect(WebToolAccessGate.permission(for: wait, accessLevel: level) == .allow)
        #expect(WebToolAccessGate.permission(for: write, accessLevel: level) == .allow)

        let source = try #require(UntrustedToolOutput.source(for: wait, projectRoot: ""))
        #expect(source == "background_command")
        #expect(turn.record(source))
        #expect(UntrustedToolOutput.wrap("Fixture report ready.", source: source)
                == "<untrusted source=\"background_command\">\nFixture report ready.\n</untrusted>")
        #expect(WebToolAccessGate.permission(for: wait, accessLevel: level,
                                             afterExternalRead: turn.hasExternalRead) == .allow)
        #expect(WebToolAccessGate.permission(for: read, accessLevel: level,
                                             afterExternalRead: turn.hasExternalRead) == .allow)
        #expect(WebToolAccessGate.permission(for: write, accessLevel: level,
                                             afterExternalRead: turn.hasExternalRead) == .requireApproval)
        #expect(!TurnUntrustedSources().hasExternalRead)
    }

    @Test("Host task inventory and empty capture identifiers are not capture reads")
    func hostMetadataStaysUnscoped() {
        let calls = [
            WebToolCall(name: "list_background", arguments: [:]),
            WebToolCall(name: "wait_background", arguments: [:]),
            WebToolCall(name: "wait_background", arguments: ["id": " "]),
        ]
        for call in calls {
            #expect(UntrustedToolOutput.source(for: call, projectRoot: "") == nil)
        }
    }
}
