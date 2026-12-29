import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Project check explicit approval", .serialized, .timeLimit(.minutes(1)))
struct ProjectCheckApprovalFlowTests {
    private enum ConsentCase: CaseIterable, Sendable {
        case rejected, staleBeforePrompt, staleAfterPrompt, staleDuringProgress, approved
    }

    @Test("Actual /test and /verify preparations display exact owner and commands; only current explicit approval reaches a fake")
    func exactProposalAndConfirmation() async throws {
        try #require(TestRunDetector.isRunningTests)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-project-approval-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            do { try FileManager.default.removeItem(at: directory) } catch { Issue.record(error) }
        }
        try Data().write(to: directory.appendingPathComponent("Package.swift"))
        // The directory marker alone is enough for the proposal. This is not a Git repository.
        try FileManager.default.createDirectory(at: directory.appendingPathComponent(".git"), withIntermediateDirectories: false)
        let exactRoot = directory.resolvingSymlinksInPath().path
        for verify in [false, true] {
            let preparation = ProjectCommandChecks.prepare(directory: directory.path, arguments: "Fixture", verify: verify)
            guard case .ready(let proposed) = preparation else {
                Issue.record("Expected synthetic Swift test proposal")
                continue
            }
            let commands = verify
                ? ["git --no-pager diff --check --no-ext-diff --no-textconv HEAD --", "swift test --filter Fixture"]
                : ["swift test --filter Fixture"]
            #expect(proposed.directory == exactRoot && proposed.commands == commands)
            let expectedPrompt = ([exactRoot] + commands).joined(separator: "\n\n")
            #expect(ProjectCheckApprovalFlow.confirmationText(for: proposed) == expectedPrompt)
            for scenario in ConsentCase.allCases {
                let initialVisit = UUID()
                var visit = scenario == .staleBeforePrompt ? UUID() : initialVisit
                var prompts: [String] = []
                var progress: [[String]] = []
                var executed: [[String]] = []
                let result = await ProjectCheckApprovalFlow.run(preparation: preparation,
                    ownerIsCurrent: { visit == initialVisit }, confirm: { checks in
                        prompts.append(ProjectCheckApprovalFlow.confirmationText(for: checks))
                        await Task.yield()
                        if scenario == .staleAfterPrompt { visit = UUID() }
                        return scenario != .rejected
                    }, progress: { checks in
                        progress.append(checks.commands)
                        if scenario == .staleDuringProgress { visit = UUID() }
                    }, execute: { checks in
                        // No default runner, actual Git command, or external process is called.
                        executed.append(checks.commands)
                        #expect(checks.directory == exactRoot)
                        return "synthetic result"
                    })
                #expect(result == (scenario == .approved ? .completed("synthetic result") : .cancelled))
                #expect(prompts == (scenario == .staleBeforePrompt ? [] : [expectedPrompt]))
                let reportedProgress = scenario == .approved || scenario == .staleDuringProgress
                #expect(progress == (reportedProgress ? [commands] : []))
                #expect(executed == (scenario == .approved ? [commands] : []))
            }
        }
    }

    @Test("Missing runner or invalid selector opens no confirmation and starts no fake runner")
    func noRunnerAndInvalidSelector() async throws {
        try #require(TestRunDetector.isRunningTests)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-project-no-runner-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            do { try FileManager.default.removeItem(at: directory) } catch { Issue.record(error) }
        }
        let missing = ProjectCommandChecks.prepare(directory: directory.path, arguments: "", verify: false)
        try Data().write(to: directory.appendingPathComponent("Package.swift"))
        let invalid = ProjectCommandChecks.prepare(directory: directory.path, arguments: "invalid selector", verify: true)
        let cases: [(ProjectCommandChecks.Preparation, ProjectCheckApprovalFlow.Outcome)] = [
            (missing, .noRunner), (invalid, .invalidSelector)
        ]
        for (preparation, expected) in cases {
            let result = await ProjectCheckApprovalFlow.run(preparation: preparation,
                ownerIsCurrent: { true }, confirm: { _ in Issue.record("Unexpected confirmation"); return true },
                progress: { _ in Issue.record("Unexpected progress") },
                execute: { _ in Issue.record("Unexpected fake runner"); return nil })
            #expect(result == expected)
        }
    }
}
