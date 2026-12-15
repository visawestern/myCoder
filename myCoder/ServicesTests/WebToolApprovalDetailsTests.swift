import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Tool approval — detailed request shown before a local model runs a tool")
struct WebToolApprovalDetailsTests {

    @Test("parameter id and preview values are exposed for the approval card")
    func parameterPresentation() {
        let parameter = WebToolApprovalParameter(name: "path", value: "A.swift")
        #expect(parameter.id == "path")

        let write = WebToolApprovalDetails(
            call: WebToolCall(name: "write_file", arguments: [
                "path": "A.swift", "content": "hello"
            ]), projectRoot: "/tmp/project")
        #expect(write.parameters.first?.value == "\"hello\" (5 chars)")
        #expect(write.impact.contains("A.swift"))

        let edit = WebToolApprovalDetails(
            call: WebToolCall(name: "edit_file", arguments: [
                "path": "A.swift", "old": "a", "new": "bb"
            ]), projectRoot: "/tmp/project")
        #expect(edit.impact.contains("1") && edit.impact.contains("2"))
    }

    @Test("write_file request explains action, target, arguments and effect")
    func writeFileDetails() {
        let details = WebToolApprovalDetails(
            call: WebToolCall(
                name: "write_file",
                arguments: ["path": "Sources/A.swift", "content": "let a = 1\n"]
            ),
            projectRoot: "/tmp/project",
            modelContext: "I will create the entry point.\n```tool\n{\"name\":\"read_file\"}\n```"
        )

        #expect(details.tool == "write_file")
        #expect(details.action.contains("Create or overwrite"))
        #expect(details.location == "Sources/A.swift")
        #expect(details.projectRoot == "/tmp/project")
        #expect(details.parameters.map(\.name) == ["content", "path"])
        #expect(details.parameters.first?.value == "\"let a = 1\\n\" (10 chars)")
        #expect(details.impact == "Creates or replaces Sources/A.swift with 10 characters of content.")
        #expect(details.rationale == "I will create the entry point.")

        let message = details.formattedMessage
        #expect(message.contains("Tool: write_file"))
        #expect(message.contains("Action: Create or overwrite a file."))
        #expect(message.contains("Location: Sources/A.swift"))
        #expect(message.contains("Project: /tmp/project"))
        #expect(message.contains("Model context: I will create the entry point."))
        #expect(message.contains("Parameters:"))
        #expect(message.contains("  - content = \"let a = 1\\n\" (10 chars)"))
        #expect(message.contains("myCoder is paused until you choose Allow or Deny."))
    }

    @Test("run_command request exposes the exact command, working directory and machine risk")
    func runCommandDetails() {
        let details = WebToolApprovalDetails(
            call: WebToolCall(name: "run_command", arguments: ["command": "swift test"]),
            projectRoot: "/tmp/project"
        )

        #expect(details.action == "Run a shell command on this machine.")
        #expect(details.location == "Working directory: /tmp/project")
        #expect(details.parameters == [WebToolApprovalParameter(name: "command", value: "swift test")])
        #expect(details.impact.contains("your user permissions"))
        #expect(details.formattedMessage.contains("command = swift test"))
    }

    @Test("destructive run_command is flagged and its risk is explained in the card")
    func destructiveRunCommandIsFlagged() {
        let details = WebToolApprovalDetails(
            call: WebToolCall(
                name: "run_command",
                arguments: ["command": "rsync -a --delete api/ prod:/srv/api/"]
            ),
            projectRoot: "/tmp/project"
        )

        #expect(details.isDestructive)
        #expect(details.destructiveReason?.lowercased().contains("rsync") == true)
        #expect(details.formattedMessage.contains("Risk: DESTRUCTIVE"))
    }

    @Test("ordinary run_command is not flagged as destructive")
    func ordinaryRunCommandIsNotFlagged() {
        let details = WebToolApprovalDetails(
            call: WebToolCall(name: "run_command", arguments: ["command": "swift test"]),
            projectRoot: "/tmp/project"
        )

        #expect(!details.isDestructive)
        #expect(details.destructiveReason == nil)
        #expect(!details.formattedMessage.contains("Risk: DESTRUCTIVE"))
    }

    @Test("edit_file request reports old/new sizes and keeps every parameter")
    func editFileDetails() {
        let details = WebToolApprovalDetails(
            call: WebToolCall(
                name: "edit_file",
                arguments: ["path": "Sources/A.swift", "old": "foo", "new": "bar"]
            ),
            projectRoot: "/tmp/project"
        )

        #expect(details.action == "Replace an exact substring in an existing file.")
        #expect(details.impact == "Replaces 3 characters with 3 characters in Sources/A.swift.")
        #expect(details.parameters.map(\.name) == ["new", "old", "path"])
    }

    @Test("sensitive argument names are redacted in the dialog")
    func sensitiveArgumentsRedacted() {
        let details = WebToolApprovalDetails(
            call: WebToolCall(
                name: "run_command",
                arguments: ["command": "curl api", "token": "sk-live-secret", "api_key": "abc"]
            ),
            projectRoot: "/tmp/project"
        )

        let values = Dictionary(uniqueKeysWithValues: details.parameters.map { ($0.name, $0.value) })
        #expect(values["token"] == "<redacted>")
        #expect(values["api_key"] == "<redacted>")
        #expect(values["command"] == "curl api")
    }

    @Test("missing model context is omitted instead of rendering an empty why line")
    func missingRationaleOmitted() {
        let details = WebToolApprovalDetails(
            call: WebToolCall(name: "git_commit", arguments: ["message": "feat: x"]),
            projectRoot: "/tmp/project"
        )

        #expect(details.rationale == nil)
        #expect(!details.formattedMessage.contains("Model context:"))
        #expect(details.impact.contains("git commit"))
    }
}

// The mailbox is a plain thread-safe class (NSLock + DispatchSemaphore), so
// the suite must NOT be @MainActor: under the full parallel run the main actor
// was busy with UI suites and the fixed 2 s wait timed out before the test's
// own `Task.sleep` even returned (2026-11-13). Nothing here needs the main
// actor, and the wait budget is now generous instead of timing-dependent.
@Suite("Tool approval — blocking mailbox")
struct WebToolApprovalBoxTests {

    @Test("every known tool gets a non-empty action and an honest effect")
    func everyToolDescribesItself() {
        for tool in WebEmulatedTool.allCases {
            let details = WebToolApprovalDetails(
                call: WebToolCall(name: tool.rawValue, arguments: [
                    "path": "Sources/A.swift", "content": "x", "old": "a", "new": "b"
                ]),
                projectRoot: "/tmp/project"
            )
            #expect(details.action.isEmpty == false, "no action for \(tool.rawValue)")
            #expect(details.impact.isEmpty == false, "no impact for \(tool.rawValue)")
            #expect(details.formattedMessage.contains("Action: \(details.action)"))
        }
        let unknown = WebToolApprovalDetails(
            call: WebToolCall(name: "brand_new_tool", arguments: ["path": "f"]),
            projectRoot: "/tmp/project"
        )
        #expect(unknown.action.contains("unrecognized by this build"))
        #expect(unknown.impact.contains("not recognized"))
    }

    @Test("long argument values are bounded without losing the original size")
    func longValuesAreBounded() {
        let details = WebToolApprovalDetails(
            call: WebToolCall(name: "run_command", arguments: [
                "command": String(repeating: "x", count: 2_100),
                "path": String(repeating: "p", count: 600)
            ]),
            projectRoot: "/tmp/project"
        )
        let command = details.parameters.first(where: { $0.name == "command" })?.value ?? ""
        #expect(command.hasSuffix("chars)"))
        #expect(command.count < 2_100)
        let path = details.parameters.first(where: { $0.name == "path" })?.value ?? ""
        #expect(path.contains("600 chars)"))
    }

    @Test("the verdict is delivered only after the user resolves the pending request")
    func blocksUntilResolved() async {
        let box = WebToolApprovalBox()
        let request = WebToolApprovalRequest(id: "req-1", tool: "write_file", message: "write")
        box.post(request)

        // Deterministic precondition: nothing is answered before the user acts.
        #expect(box.verdict(for: "req-1") == nil)
        #expect(box.current()?.id == "req-1")

        let waiting = Task.detached {
            box.awaitAnswer(timeoutSeconds: 30)
        }
        box.resolve(id: "req-1", approved: true)

        #expect(await waiting.value == true)
        #expect(box.verdict(for: "req-1") == true)
    }

    @Test("a stale or mismatched approval id cannot release the current request")
    func staleResolutionIgnored() async {
        let box = WebToolApprovalBox()
        box.post(WebToolApprovalRequest(id: "current", tool: "run_command", message: "run"))
        box.resolve(id: "old", approved: true)

        // The stale id was dropped: the request is still pending and unanswered.
        #expect(box.current()?.id == "current")
        #expect(box.verdict(for: "current") == nil)

        let waiting = Task.detached {
            box.awaitAnswer(timeoutSeconds: 30)
        }
        box.resolve(id: "current", approved: false)

        #expect(await waiting.value == false)
    }
}
