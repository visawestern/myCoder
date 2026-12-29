import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Physical local read failures emit bounded host facts without granting access")
struct OrdinaryPhysicalReadFailureProducerTests {
    private typealias Fact = OrdinaryPhysicalReadFailureFact
    private typealias Failure = OrdinaryPhysicalLocalReadFailureObservation
    private typealias Success = OrdinaryPhysicalLocalReadObservation
    private typealias Policy = OrdinaryRepeatReadPolicy<UUID, UUID>

    private final class Recorder: Sendable {
        let failures = Mutex<[Failure]>([])
        let successes = Mutex<[Success]>([])
    }

    @Test("Real missing text/directory and actual failed text window bind exact result; literal error text remains success")
    func actualFileFailuresAndWindow() async throws {
        let root = try makeRoot()
        defer {
            // The fixture owns this unique synthetic directory.
            try? FileManager.default.removeItem(at: root)
        }
        let recorder = Recorder()
        let executor = makeExecutor(root: root, recorder: recorder)
        for ext in ["txt", "svg"] {
            let file = "literal." + ext
            let content = "error: legitimate synthetic content\nsecond line"
            try Data(content.utf8).write(to: root.appendingPathComponent(file))
            let success = await executor.execute(.init(name: "read_file", arguments: ["path": file]))
            #expect(success == content)
            let args = ["path": file, "offset": "3", "limit": "1"]
            let beyond = await executor.execute(.init(name: "read_file", arguments: args))
            #expect(beyond == "error: offset 3 is beyond the end of \(file) (2 lines)")
            try requireLatest(recorder, name: "read_file", arguments: args, result: beyond,
                              fact: .requestedWindowOutsideFile)
            let missingArgs = ["path": "missing." + ext]
            let missing = await executor.execute(.init(name: "read_file", arguments: missingArgs))
            #expect(missing == "error: cannot read missing." + ext)
            try requireLatest(recorder, name: "read_file", arguments: missingArgs,
                              result: missing, fact: .pathMissing)
        }
        let args = ["path": "missing-directory"]
        let missing = await executor.execute(.init(name: "list_dir", arguments: args))
        #expect(missing == "error: cannot list missing-directory")
        try requireLatest(recorder, name: "list_dir", arguments: args, result: missing, fact: .pathMissing)
        #expect(recorder.failures.withLock { $0.count } == 5)
        #expect(recorder.successes.withLock { $0.count } == 2)
    }

    @Test("Real literal quote-shaped failure binds the exact feedback bytes and never probes the corrected path")
    func quotedMissingDoesNotTryAlternate() async throws {
        let root = try makeRoot()
        defer {
            // The fixture owns this unique synthetic directory.
            try? FileManager.default.removeItem(at: root)
        }
        let target = root.appendingPathComponent("real directory", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data().write(to: target.appendingPathComponent("SYNTHETIC_MARKER"))
        let recorder = Recorder()
        let manager = FaultingDirectories()
        let executor = makeExecutor(root: root, recorder: recorder, fileManager: manager)
        for delimiter in ["\"", "'"] {
            let raw = delimiter + target.path + delimiter
            let args = ["path": raw]
            let result = await executor.execute(.init(name: "list_dir", arguments: args))
            let hint = "The supplied path value contains literal surrounding quotes. If they were only syntax, remove them from the value; keep them if part of the intended filename. No alternate path was attempted."
            #expect(result == "error: cannot list \(raw)\n" + hint)
            #expect(!result.contains("SYNTHETIC_MARKER"))
            try requireLatest(recorder, name: "list_dir", arguments: args, result: result, fact: .pathMissing)
        }
        let paths = manager.paths.withLock { $0.map { Data($0.utf8) } }
        let expected = ["\"", "'"].map { delimiter in
            Data(root.appendingPathComponent(delimiter + target.path + delimiter).path.utf8)
        }
        #expect(paths == expected)
        #expect(!paths.contains(Data(target.path.utf8)))
        #expect(recorder.failures.withLock { $0.count } == 2)
        #expect(recorder.successes.withLock { $0.count } == 0)
    }

    @Test("Actual executor catch distinguishes injected transient/OS denial/unknown; cancellation and refused routes do not observe")
    func typedFaultsAndAccessBoundary() async throws {
        let root = try makeRoot()
        defer {
            // The fixture owns this unique synthetic directory.
            try? FileManager.default.removeItem(at: root)
        }
        let project = root.appendingPathComponent("project", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        for directory in [project, outside] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        let recorder = Recorder()
        let manager = FaultingDirectories()
        let executor = makeExecutor(root: project, recorder: recorder, fileManager: manager)
        let faults: [(String, Fact)] = [("busy", .temporarilyBusy), ("denied", .filesystemAccessDenied),
                                        ("unknown", .failedUnknown)]
        for (path, fact) in faults {
            let args = ["path": path]
            let result = await executor.execute(.init(name: "list_dir", arguments: args))
            #expect(result == "error: cannot list \(path)")
            try requireLatest(recorder, name: "list_dir", arguments: args, result: result, fact: fact)
        }
        let cancelled = await executor.execute(.init(name: "list_dir", arguments: ["path": "cancelled"]))
        #expect(cancelled == "error: cannot list cancelled")
        _ = await executor.execute(.init(name: "list_dir", arguments: ["path": ""]))
        _ = await executor.execute(.init(name: "list_dir", arguments: ["path": "plan://"]))
        _ = await executor.execute(.init(name: "read_file", arguments: ["path": "missing.png"]))
        let external = WebToolCall(name: "list_dir", arguments: ["path": outside.appendingPathComponent("busy").path])
        #expect(WebToolAccessGate.permission(for: external, accessLevel: .askBeforeChanges,
                                             projectRoot: project.path) == .requireApproval)
        _ = await executor.execute(external)
        _ = await executor.execute(external, userApproved: true)
        #expect(recorder.failures.withLock { $0.count } == faults.count)
        #expect(recorder.successes.withLock { $0.count } == 0)
        let actualPaths = manager.paths.withLock { $0 }
        #expect(actualPaths.map { URL(fileURLWithPath: $0).lastPathComponent } ==
            ["busy", "denied", "unknown", "cancelled", "busy"])
    }

    private final class FaultingDirectories: FileManager, @unchecked Sendable {
        let paths = Mutex<[String]>([])

        override func contentsOfDirectory(atPath path: String) throws -> [String] {
            paths.withLock { $0.append(path) }
            switch URL(fileURLWithPath: path).lastPathComponent {
            case "busy": throw POSIXError(.EBUSY)
            case "denied": throw POSIXError(.EACCES)
            case "cancelled": throw POSIXError(.ECANCELED)
            case "unknown": throw NSError(domain: "synthetic.local.read.failure", code: 1)
            default: return try super.contentsOfDirectory(atPath: path)
            }
        }
    }

    private func makeRoot() throws -> URL {
        let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        let root = base.appendingPathComponent("mycoder-local-read-failure-" + UUID().uuidString,
                                              isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        return root
    }

    private func makeExecutor(root: URL, recorder: Recorder,
                              fileManager: FileManager = .default) -> ProjectWebToolExecutor {
        var executor = ProjectWebToolExecutor(projectRoot: root.path, fileManager: fileManager,
            accessLevel: .askBeforeChanges, homeDirectory: root,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
        executor.physicalLocalReadObservation = { item in recorder.successes.withLock { $0.append(item) } }
        executor.physicalLocalReadFailureObservation = { item in recorder.failures.withLock { $0.append(item) } }
        return executor
    }

    private func requireLatest(_ recorder: Recorder, name: String, arguments: [String: String],
                               result: String, fact: Fact) throws {
        let failure = try #require(recorder.failures.withLock { $0.last })
        #expect(failure.fact == fact)
        #expect(failure.returnedTextSHA256 == Policy.wireDigest(result))
        let call = NativeToolCall(name: name, arguments: NativeToolCall.jsonArguments(arguments))
        let receipt = try #require(OrdinaryPhysicalReadFailureReceipt.verified(
            observation: failure, call: call, returnedText: result))
        #expect(receipt.fact == fact)
        #expect(receipt.matches(call: call, returnedText: result))
        #expect(!receipt.matches(call: call, returnedText: result + " "))
    }
}
