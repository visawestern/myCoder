import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

extension ProjectContinuationEvidenceTests {
    /// One-shot project decisions must not become stale human permissions.
    @MainActor
    @Test func delegatedProjectEditsAndRemoteRisk() async throws {
        let fixture = try Fixture()
        defer { fixture.discard() }
        let registered = ProjectRegistryEntry(path: fixture.project.path)
        let root = registered.path
        try #require(URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath().path.utf8
            .elementsEqual(fixture.project.resolvingSymlinksInPath().path.utf8))
        let session = ChatSession(id: "decision", directory: root)
        var executor = ProjectWebToolExecutor(projectRoot: root, sessionId: session.id, messageId: "decision-turn",
            accessLevel: .askBeforeChanges, homeDirectory: fixture.home,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: fixture.home)))
        let projectScope = try #require(ProjectContinuationEvidence.projectSearchScope(
            session: session, registeredProjects: [registered],
            workingDirectory: root, isProjectless: false))
        executor.projectSearchScope = projectScope
        let effectiveScope = try #require(executor.effectiveProjectSearchScope, "Exact registered executor scope must exist")
        try #require(effectiveScope.matches(sessionID: executor.sessionId, workingDirectory: executor.projectRoot))
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: session.id, assistantID: "decision-turn")
        let presenter = ScopePresenter()
        let state = DirectTurnEngineState()
        let runtime = LocalTurnToolRuntime(executor: executor, state: state, presenter: presenter,
            assistantID: "decision-turn", sessionID: session.id,
            projectRoot: root, agentMode: .build, accessLevel: { .askBeforeChanges },
            phases: phases, turn: turn)

        let file = "tests/мой файл.py"
        let write = WebToolCall(name: "write_file", arguments: ["path": file, "content": "one"])
        let edit = WebToolCall(name: "edit_file", arguments: ["path": file, "old": "one", "new": "two"])
        let append = WebToolCall(name: "append_file", arguments: ["path": file, "content": "three"])
        let read = WebToolCall(name: "read_file", arguments: ["path": file])
        guard case .deny = await runtime.approve(write, afterExternalRead: false) else {
            Issue.record("Manual mode skipped approval"); return
        }
        #expect(presenter.approvals == 1)
        presenter.delegatesToolDecisions = true
        let presented: any TurnApprovalPresenter = presenter
        try #require(presented.delegatesToolDecisions, "Protocol witness must enable the live delegated mode")
        try #require(OrchestratorToolRisk.route(write, executor: executor) == .projectEdit,
                     "The exact owned write must classify as a routine project edit")
        let prepared = try #require(LocalToolCallPreparation.prepare(
            [write], modelContext: state.finalText, projectRoot: root, projectSearchScope: effectiveScope,
            accessLevel: .askBeforeChanges, agentMode: .build, afterExternalRead: false,
            mcp: executor.mcpRuntime).first)
        try #require(prepared.validationError == nil && prepared.denialReason == nil)
        let card = try #require(prepared.approval, "The routine edit must reach the delegated approval decision")
        try #require(!OrchestratorAutoAnswerLogic.isCriticalApproval(card),
                     "The exact routine edit must not require a direct user verdict")
        for call in [write, edit, append, read] {
            #expect(await runtime.approve(call, afterExternalRead: false) == .allow)
            let result = await runtime.execute(call)
            #expect(!result.hasPrefix("error:"), "\(result)")
            if call.name == "read_file" { #expect(result.contains("two") && result.contains("three")) }
        }
        #expect(presenter.approvals == 1)
        #expect(presenter.assessments.isEmpty)
        #expect(state.approvedCalls.isEmpty)
        let outside = fixture.home.appendingPathComponent("outside")
        try "unchanged".write(to: outside, atomically: true, encoding: .utf8)
        let link = fixture.project.appendingPathComponent("link")
        let swapped = WebToolCall(name: "write_file", arguments: ["path": "link", "content": "blocked"])
        #expect(await runtime.approve(swapped, afterExternalRead: false) == .allow)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let refused = await runtime.executeOutcome(swapped)
        #expect(refused.disposition == .denied)
        #expect(try String(contentsOf: outside, encoding: .utf8) == "unchanged")
        try FileManager.default.linkItem(at: outside, to: fixture.project.appendingPathComponent("hard"))
        for path in ["link", "hard", ".env", ".git/config", ".ssh/authorized_keys",
                     "../outside", ".github/workflows/release.yml", "x/../y", "private.pem"] {
            let call = WebToolCall(name: "write_file", arguments: ["path": path, "content": "x"])
            #expect(OrchestratorToolRisk.route(call, executor: executor) == .manual, "\(path)")
        }
        for command in ["cargo test --configuration release", "swift test --offline",
                        "cargo test --no-parallel", "swift build --parallel", "swift test --release"] {
            let call = WebToolCall(name: "run_command", arguments: ["command": command])
            #expect(OrchestratorToolRisk.route(call, executor: executor) == .manual, "\(command)")
        }
        let grant = PendingToolApproval(callID: "external", tool: "read_file", message: "", accessGrant: "/tmp")
        #expect(OrchestratorAutoAnswerLogic.isCriticalApproval(grant))

        // Only ask the injected verdict provider. Never execute commands in this test.
        presenter.decision = true
        for command in ["swift test --jobs 8", "python3 -m unittest", "cargo test --locked"] {
            let call = WebToolCall(name: "run_command", arguments: ["command": command])
            #expect(await runtime.approve(call, afterExternalRead: executor.untrustedSources.hasExternalRead) == .allow)
            #expect(presenter.assessments.last?.contains(command) == true)
            executor.untrustedSources.record("run_command", assessedCommand: true)
        }
        #expect(presenter.assessments.count == 3)
        #expect(presenter.approvals == 1)
        for command in ["ssh app-a 'uname -a'", "ssh app-b 'systemctl status api'",
                        "rsync -av dist/ app-a:/srv/demo/", "swift test --package-path ../other",
                        "python3 -c 'print(1)'", "swift test && echo other"] {
            let call = WebToolCall(name: "run_command", arguments: ["command": command])
            #expect(await runtime.approve(call, afterExternalRead: true) != .allow)
        }
        #expect(presenter.approvals == 7)
        #expect(presenter.assessments.count == 3)
        presenter.decision = nil
        let unknown = WebToolCall(name: "run_command", arguments: ["command": "swift build"])
        #expect(await runtime.approve(unknown, afterExternalRead: true) != .allow)
        #expect(presenter.approvals == 7)
        #expect(presenter.assessments.count == 4)
        presenter.decision = true
        for command in ["ssh app-a 'sudo systemctl stop sshd'", "ssh -O exit app-a",
                        "ssh app-a 'rm -rf /'", "diskutil eraseDisk APFS X /dev/disk0"] {
            let call = WebToolCall(name: "run_command", arguments: ["command": command])
            #expect(await runtime.approve(call, afterExternalRead: true) != .allow, "\(command)")
        }
        #expect(presenter.assessments.count == 4)
        executor.untrustedSources.record("web_fetch:fixture.invalid")
        #expect(!executor.untrustedSources.hasOnlyReviewedCommands)
        let previous = presenter.approvals
        presenter.decision = false
        #expect(await runtime.approve(edit, afterExternalRead: true) != .allow)
        #expect(presenter.approvals == previous)
        #expect(presenter.assessments.count == 5)
        presenter.decision = true
        #expect(await runtime.approve(edit, afterExternalRead: true) == .allow)
        #expect(presenter.assessments.count == 6)
        #expect(presenter.approvals == previous)
        #expect(await runtime.approve(unknown, afterExternalRead: true) != .allow)
        #expect(presenter.approvals == previous + 1)
        #expect(state.approvedCalls.isEmpty)
    }
}
