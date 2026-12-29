import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Explicit empty or malformed directory argument never reads a target")
struct ListDirectoryInvalidPathExecutionTests {
    private final class CountingFileManager: FileManager, @unchecked Sendable {
        private let lock = NSLock()
        private var listings: [String] = []
        override func contentsOfDirectory(atPath path: String) throws -> [String] {
            lock.lock()
            listings.append(path)
            lock.unlock()
            return try super.contentsOfDirectory(atPath: path)
        }
        func snapshot() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return listings
        }
    }

    @Test("Real executor sees no list attempt for invalid text calls, including direct approval")
    func invalidNeverLists() async throws {
        let fm = CountingFileManager()
        let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(
            "mycoder-invalid-list-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let marker = "SYNTHETIC_ROOT_MARKER"
        try Data().write(to: root.appendingPathComponent(marker))
        let executor = ProjectWebToolExecutor(
            projectRoot: root.path, fileManager: fm, accessLevel: .askBeforeChanges,
            homeDirectory: root, services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
        let wires = [
            #"{"name":"list_dir","args":{"path":null}}"#,
            #"{"name":"list_dir","args":{"path":{}}}"#,
            #"<list_dir>path=""</list_dir>"#,
            #"<tool_call>list_dir<arg_key>folder</arg_key><arg_value></arg_value></tool_call>"#,
            #"{"name":"list_dir","args":{"path":null,"path":"valid"}}"#,
            #"{"name":"list_dir","args":{"path":"valid","path":null}}"#,
            #"<list_dir>path="" path="valid"</list_dir>"#,
            #"<list_dir>path="valid" path=""</list_dir>"#,
            #"<list_dir>path="unterminated</list_dir>"#,
            #"<tool_call><name>list_dir</name><args>{"path":null,"path":"valid"}</args></tool_call>"#,
            #"<|DSML| invoke name="list_dir"><|DSML| parameter name="path" string="true"></|DSML| parameter><|DSML| parameter name="path" string="true">valid</|DSML| parameter></|DSML| invoke>"#,
            #"<start_function_call>call:list_dir{path:null}<end_function_call>"#,
            #"<start_function_call>call:list_dir{path:<|"|>unterminated}<end_function_call>"#,
            #"{"name":"list_dir","args":{},"arguments":{"path":null}}"#,
            #"{"name":"list_dir","args":{"path":null},"args":{"path":"valid"}}"#,
            #"{"name":"list_dir","args":{"path":"valid"},"args":{"path":null}}"#,
            #"<list_dir>path= limit=5</list_dir>"#,
        ]
        let batches = wires.map { WebToolProtocolEmulator.parseToolCalls(from: $0) }
        #expect(batches.allSatisfy { !$0.isEmpty })
        let calls = batches.flatMap { $0 }
        for call in calls {
            #expect(await executor.execute(call) == ListDirectoryPathArguments.errorText)
            #expect(await executor.execute(call, userApproved: true) == ListDirectoryPathArguments.errorText)
        }
        #expect(fm.snapshot().isEmpty)
        let omitted = await executor.execute(WebToolCall(name: "list_dir", arguments: [:]))
        #expect(omitted == marker)
        #expect(fm.snapshot().count == 1)
        let targetName = "โฟลเดอร์\u{00a0} \"literal\""
        let target = root.appendingPathComponent(targetName, isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        try Data().write(to: target.appendingPathComponent("SYNTHETIC_TARGET_MARKER"))
        let literal = await executor.execute(WebToolCall(name: "LS", arguments: ["folder": targetName]))
        #expect(literal == "SYNTHETIC_TARGET_MARKER")
        #expect(fm.snapshot().count == 2)
        #expect(Data((fm.snapshot().last ?? "").utf8) == Data(target.path.utf8))
    }
}
