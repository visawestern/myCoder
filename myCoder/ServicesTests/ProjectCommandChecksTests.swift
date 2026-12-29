import Foundation
import Testing
@testable import MyCoderServices

struct ProjectCommandChecksTests {
    @Test("Verify approval and exit statuses are checked without launching processes")
    func verifyRoutesOnlyToInjectedRunner() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) } }
        try "".write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        // This is only a marker for the proposal. No Git repository or subprocess is created.
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        guard case .ready(let checks) = ProjectCommandChecks.prepare(directory: root.path, arguments: "Fixture", verify: true) else {
            Issue.record("Expected an isolated Swift test proposal")
            return
        }
        let expected = ["git --no-pager diff --check --no-ext-diff --no-textconv HEAD --", "swift test --filter Fixture"]
        #expect(checks.commands == expected)
        var captured: [(String, String)] = []
        let fakeRunner: (String, String) -> ProjectShellResult = { command, directory in
            captured.append((command, directory))
            return command == expected[0] ? .init(output: "synthetic whitespace error", exitCode: 2)
                : .init(output: "Authorization: Bearer abcdefgh12345678", exitCode: 0)
        }
        #expect(checks.execute(approved: false, run: fakeRunner) == nil)
        #expect(captured.isEmpty)
        let reply = try #require(checks.execute(approved: true, run: fakeRunner))
        #expect(captured.map { $0.0 } == expected)
        #expect(captured.map { $0.1 } == [checks.directory, checks.directory])
        #expect(reply.contains("exit 2") && reply.contains("synthetic whitespace error") && reply.contains("exit 0"))
        #expect(!reply.contains("abcdefgh12345678"))
    }

    @Test("TODO scan returns only bounded own-project text")
    func todoScopeAndLimit() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("project")
        let ignored = root.appendingPathComponent("ignored")
        try FileManager.default.createDirectory(at: ignored, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: parent) } catch { Issue.record(error) } }
        let outside = parent.appendingPathComponent("outside.txt")
        try "TODO outside".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.txt"), withDestinationURL: outside)
        try "ignored/\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "TODO ignored".write(to: ignored.appendingPathComponent("ignore.txt"), atomically: true, encoding: .utf8)
        try "TODO private marker".write(to: root.appendingPathComponent("secrets.json"), atomically: true, encoding: .utf8)
        try (Data("TODO binary marker".utf8) + Data([0])).write(to: root.appendingPathComponent("binary.txt"))
        try "note\n// TODO own first\n// FIXME own second\n".write(
            to: root.appendingPathComponent("visible.swift"), atomically: true, encoding: .utf8)
        let report = ProjectTodoSearch.scan(directory: root.path, filter: "")
        #expect(report.lines == ["visible.swift:2: // TODO own first", "visible.swift:3: // FIXME own second"])
        #expect(report.files == 1)
        let limited = ProjectTodoSearch.scan(directory: root.path, filter: "own", limit: 1)
        #expect(limited.lines == ["visible.swift:2: // TODO own first"])
        #expect(limited.partial)
    }

    @Test func localActionsAndPermission() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) } }
        try "// TODO: resize\n// FIXME: link\n".write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        #expect(ProjectTodoSearch.scan(directory: root.path, filter: "resize").lines.count == 1)
        guard case .ready(let action) = ProjectCommandChecks.prepare(directory: root.path, arguments: "ChatTests", verify: false) else {
            Issue.record("Expected Swift runner")
            return
        }
        #expect(action.commands == ["swift test --filter ChatTests"])
        #expect(action.execute(approved: false) == nil)
        guard case .invalidSelector = ProjectCommandChecks.prepare(directory: root.path, arguments: "a; echo b", verify: false)
        else { Issue.record("Shell syntax accepted"); return }
    }
}
