import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Physical ordinary read observation comes only from actual local success")
struct OrdinaryPhysicalReadProducerTests {
    @Test("Real synthetic local I/O emits exact digest; invalid, missing, virtual and external calls do not")
    func actualSuccessOnly() async throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(
            "mycoder-local-read-proof-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        let root = base.appendingPathComponent("project", isDirectory: true)
        let external = base.appendingPathComponent("outside", isDirectory: true)
        for dir in [root, external, root.appendingPathComponent("empty", isDirectory: true)] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        }
        let file = root.appendingPathComponent("fixture.txt")
        try Data("error: this is legitimate synthetic text, not a host failure".utf8).write(to: file)
        try Data("outside synthetic".utf8).write(to: external.appendingPathComponent("outside.txt"))
        let received = Mutex<[OrdinaryPhysicalLocalReadObservation]>([])
        var executor = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .askBeforeChanges,
            homeDirectory: base, services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: base)))
        executor.physicalLocalReadObservation = { observation in
            received.withLock { $0.append(observation) }
        }
        let empty = await executor.execute(.init(name: "list_dir", arguments: ["path": "empty"]))
        #expect(empty == "")
        let read = await executor.execute(.init(name: "read_file", arguments: ["path": "fixture.txt"]))
        #expect(read.contains("legitimate synthetic text"))
        let observations = received.withLock { $0 }
        #expect(observations.count == 2)
        #expect(observations.first?.tool == .listDir)
        #expect(observations.first?.normalizedArguments["path"] == "empty")
        #expect(observations.first?.returnedTextSHA256 ==
            OrdinaryRepeatReadPolicy<UUID, UUID>.wireDigest(empty))
        #expect(observations.last?.tool == .readFile)
        #expect(observations.last?.returnedTextSHA256 ==
            OrdinaryRepeatReadPolicy<UUID, UUID>.wireDigest(read))
        for call in [
            WebToolCall(name: "list_dir", arguments: ["path": "does-not-exist"]),
            WebToolCall(name: "list_dir", arguments: ["path": ""]),
            WebToolCall(name: "list_dir", arguments: ["path": "plan://"]),
            WebToolCall(name: "list_dir", arguments: ["path": external.path]),
            WebToolCall(name: "read_file", arguments: ["path": external.appendingPathComponent("outside.txt").path]),
        ] {
            _ = await executor.execute(call, userApproved: true)
        }
        #expect(received.withLock { $0.count } == 2)
    }

    @Test("Literal error-prefixed file and valid windows have physical proof; beyond EOF returns unchanged error without proof",
          arguments: ["txt", "svg"])
    func typedWindowOutcome(fileExtension: String) async throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(
            "mycoder-local-window-proof-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        let path = "fixture." + fileExtension
        let content = "error: this is literal file content\nsecond line\n"
        try Data(content.utf8).write(to: base.appendingPathComponent(path))
        let received = Mutex<[OrdinaryPhysicalLocalReadObservation]>([])
        var executor = ProjectWebToolExecutor(projectRoot: base.path, accessLevel: .askBeforeChanges,
            homeDirectory: base, services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: base)))
        executor.physicalLocalReadObservation = { observation in
            received.withLock { $0.append(observation) }
        }
        let samples: [([String: String], String)] = [
            (["path": path], content),
            (["path": path, "offset": "1", "limit": "1"], "[\(path): lines 1–1 of 3]\nerror: this is literal file content"),
            (["path": path, "offset": "3", "limit": "1"], "[\(path): lines 3–3 of 3]\n"),
        ]
        for (arguments, expected) in samples {
            let actual = await executor.execute(.init(name: "read_file", arguments: arguments))
            #expect(actual == expected)
        }
        let valid = received.withLock { $0 }
        try #require(valid.count == samples.count)
        for (index, sample) in samples.enumerated() {
            #expect(valid[index].tool == .readFile)
            #expect(valid[index].returnedTextSHA256 == OrdinaryRepeatReadPolicy<UUID, UUID>.wireDigest(sample.1))
            let call = NativeToolCall(name: "read_file", arguments: NativeToolCall.jsonArguments(sample.0))
            let receipt = try #require(OrdinaryPhysicalReadReceipt.verified(
                observation: valid[index], call: call, returnedText: sample.1))
            #expect(receipt.matches(call: call, returnedText: sample.1))
        }
        let beyond = await executor.execute(.init(name: "read_file",
            arguments: ["path": path, "offset": "4", "limit": "1"]))
        #expect(beyond == "error: offset 4 is beyond the end of \(path) (3 lines)")
        #expect(received.withLock { $0.count } == samples.count)

        // Actual local window remains well-defined even for the largest
        // positive host Int. It is outside the deliberately narrower
        // durable proof key's safe numeric range, not a failed physical I/O.
        let hugeArgs = ["path": path, "offset": "1", "limit": String(Int.max)]
        let huge = await executor.execute(.init(name: "read_file", arguments: hugeArgs))
        #expect(huge == "[\(path): lines 1–3 of 3]\n" + content)
        let afterHuge = received.withLock { $0 }
        try #require(afterHuge.count == samples.count + 1)
        let observation = try #require(afterHuge.last)
        #expect(observation.tool == .readFile)
        #expect(observation.returnedTextSHA256 == OrdinaryRepeatReadPolicy<UUID, UUID>.wireDigest(huge))
        let hugeCall = NativeToolCall(name: "read_file", arguments: NativeToolCall.jsonArguments(hugeArgs))
        #expect(OrdinaryRepeatReadPolicy<UUID, UUID>.readKey(for: hugeCall) == nil)
        #expect(OrdinaryPhysicalReadReceipt.verified(observation: observation, call: hugeCall,
                                                   returnedText: huge) == nil)
    }
}
