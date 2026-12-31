import Foundation
import Testing
import Synchronization
@testable import MyCoderCore
@testable import MyCoderServices

extension ProjectContinuationEvidenceTests {
    @MainActor
    @Test func localProbeDoesNotForceManualWriteOrEdit() async throws {
        let fixture = try Fixture()
        defer { fixture.discard() }
        let registered = ProjectRegistryEntry(path: fixture.project.path)
        let root = registered.path
        let owner = ChatSession(id: "probe", directory: root)
        let scope = try #require(ProjectContinuationEvidence.projectSearchScope(
            session: owner, registeredProjects: [registered], workingDirectory: root, isProjectless: false))
        let services = ToolRuntimeServices()
        var executor = ProjectWebToolExecutor(projectRoot: root, sessionId: owner.id,
            accessLevel: .askBeforeChanges, homeDirectory: fixture.home, services: services)
        executor.projectSearchScope = scope
        let calls = Mutex<[String]>([])
        executor.runtimeProbeMetadata = ProjectRuntimeProbe.Metadata(
            executable: { name, selectedRoot in
                calls.withLock { $0.append("locate:" + name + ":" + selectedRoot) }
                return "/fixture/toolchain/" + name
            },
            version: { path in
                calls.withLock { $0.append("version:" + path) }
                return path.hasSuffix("/node") ? "v22.15.0" : "Python 3.12.4"
            })
        let tests = PlanEvidenceItem(id: "node-tests", title: "Run node tests", status: "in_progress")
        services.evidence.synchronize(sessionID: executor.evidenceKey, items: [tests])
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: owner.id, assistantID: "probe-turn")
        let presenter = ScopePresenter()
        let runtime = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(),
            presenter: presenter, assistantID: "probe-turn", sessionID: owner.id,
            projectRoot: root, agentMode: .build, accessLevel: { .askBeforeChanges },
            phases: phases, turn: turn)
        let adapter = runtime.engineAdapters().executor
        let command = "which node python3 && node --version 2>/dev/null; python3 --version 2>/dev/null"
        let probe = WebToolCall(name: "run_command", arguments: ["command": command])
        for text in [command, "node -v", "command -v python3", "find . -type f"] {
            let call = WebToolCall(name: "run_command", arguments: ["command": text])
            #expect(await adapter.externalSource(of: call) == nil)
            #expect(executor.untrustedSource(for: call) == nil)
            #expect(WebToolAccessGate.permission(for: call, accessLevel: .askBeforeChanges,
                projectRoot: root, projectSearchScope: scope) == .allow)
        }
        guard case .allow = await runtime.approve(probe, afterExternalRead: false) else {
            Issue.record("Local version check required approval")
            return
        }
        let result = await adapter.execute(probe)
        #expect(result == "/fixture/toolchain/node\n/fixture/toolchain/python3\nv22.15.0\nPython 3.12.4\n(exit 0)")
        #expect(calls.withLock { $0 } == [
            "locate:node:" + root, "locate:python3:" + root,
            "locate:node:" + root, "version:/fixture/toolchain/node",
            "locate:python3:" + root, "version:/fixture/toolchain/python3"
        ])
        #expect(!services.evidence.hasEvidence(
            sessionID: executor.evidenceKey, todoID: tests.id, title: tests.title))
        #expect(!executor.untrustedSources.hasExternalRead)
        #expect(presenter.approvals == 0)
        for text in [command + "; cat ../secret", "python3 -c 'print(1)'", "python3 -m pytest",
                     "node --version >out", "which $(pwd)", "which node || true", "node -v &&",
                     "node -v &", "which node\ncat ../secret", "find . -exec cat {} +"] {
            let call = WebToolCall(name: "run_command", arguments: ["command": text])
            #expect(await adapter.externalSource(of: call) == "run_command")
            #expect(!ProjectContinuationEvidence.isScopedRead(call, scope: scope, workingDirectory: root))
        }
        #expect(!ProjectContinuationEvidence.isScopedRead(probe, scope: nil, workingDirectory: root))
        for extra in ["cwd", "background", "cmd"] {
            let call = WebToolCall(name: "run_command", arguments: ["command": command, extra: "true"])
            #expect(!ProjectContinuationEvidence.isScopedRead(call, scope: scope, workingDirectory: root))
        }
        let path = "tests/test_aquarium.py"
        let changes = [WebToolCall(name: "write_file", arguments: ["path": path, "content": "before"]),
                       WebToolCall(name: "edit_file", arguments: ["path": path, "old": "before", "new": "after"])]
        for change in changes {
            for external in [false, true] {
                let items = LocalToolCallPreparation.prepare([change], modelContext: "", projectRoot: root,
                    projectSearchScope: scope, accessLevel: .askBeforeChanges, agentMode: .build,
                    afterExternalRead: external, mcp: nil)
                let approval = try #require(items.first?.approval)
                #expect(OrchestratorAutoAnswerLogic.isCriticalApproval(approval) == external)
            }
        }
        executor.untrustedSources.record("web_fetch:fixture.invalid")
        _ = await executor.execute(probe)
        #expect(executor.untrustedSources.hasExternalRead)
    }

    @Test func runtimeProbeVersionMatchesRuntimeAndRespectsConditionalStatus() async throws {
        let wrongKind = ProjectRuntimeProbe.Metadata(executable: { name, _ in "/fixture/" + name },
            version: { path in path.hasSuffix("/node") ? "Python 3.12.4" : "v22.15.0" })
        let node = try #require(ProjectRuntimeProbe("node -v"))
        let python = try #require(ProjectRuntimeProbe("python3 --version"))
        #expect(await node.run(projectRoot: "/fixture", metadata: wrongKind)
            == "node version unavailable\n(exit 1)")
        #expect(await python.run(projectRoot: "/fixture", metadata: wrongKind)
            == "python3 version unavailable\n(exit 1)")

        let calls = Mutex<[String]>([])
        let missingNode = ProjectRuntimeProbe.Metadata(executable: { name, _ in
            calls.withLock { $0.append("locate:" + name) }
            return name == "node" ? nil : "/fixture/python3"
        }, version: { path in
            calls.withLock { $0.append("version:" + path) }
            return "Python 3.12.4\n"
        })
        let sequence = try #require(ProjectRuntimeProbe(
            "which node 2>/dev/null && node --version; python3 --version"))
        #expect(await sequence.run(projectRoot: "/fixture", metadata: missingNode)
            == "Python 3.12.4\n(exit 0)")
        let observedCalls = calls.withLock { $0 }
        #expect(observedCalls == ["locate:node", "locate:python3", "version:/fixture/python3"])
    }

    #if os(macOS)
    @Test func appleDeveloperLauncherIsReportedButNeverExecuted() async throws {
        let calls = Mutex<[String]>([])
        let launcher = ProjectRuntimeProbe.Metadata(executable: { name, _ in
            calls.withLock { $0.append("locate:" + name) }
            return "/usr/bin/python3"
        }, version: { path in
            calls.withLock { $0.append("version:" + path) }
            return "Python 3.9.6"
        })
        let probe = try #require(ProjectRuntimeProbe("which python3 && python3 -V 2>/dev/null"))
        let result = await probe.run(projectRoot: "/fixture", metadata: launcher)
        #expect(result == "/usr/bin/python3\npython3 version unavailable: Apple developer-tools launcher not run\n(exit 126)")
        let observedCalls = calls.withLock { $0 }
        #expect(observedCalls == ["locate:python3", "locate:python3"])
    }
    #endif
}
