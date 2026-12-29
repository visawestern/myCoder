import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Normal list_dir literal quote feedback")
struct NormalListDirectoryQuoteHintTests {

    @Test("Invalid quoted absolute path is not retried without quotes and legitimate literal name still works")
    func literalPathsAndFeedback() async throws {
        let fm = FileManager.default
        let root = try makePrivateRoot(using: fm)
        defer {
            // The uniquely created synthetic directory is owned by this fixture.
            try? fm.removeItem(at: root)
        }
        let target = root.appendingPathComponent("target dir", isDirectory: true)
        let quotedDirectoryName = #""literal quoted directory""#
        let literal = root.appendingPathComponent(quotedDirectoryName, isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        try fm.createDirectory(at: literal, withIntermediateDirectories: false)
        let targetMarker = "SYNTHETIC_TARGET_MARKER"
        let literalMarker = "SYNTHETIC_LITERAL_MARKER"
        try Data().write(to: target.appendingPathComponent(targetMarker))
        try Data().write(to: literal.appendingPathComponent(literalMarker))
        let executor = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess,
                                              homeDirectory: root,
                                              services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
        for quote in ["\"", "'"] {
            let raw = quote + target.path + quote
            let rejected = await executor.execute(WebToolCall(name: "list_dir", arguments: ["path": raw]))
            #expect(rejected == "error: cannot list \(raw)\nThe supplied path value contains literal surrounding quotes. If they were only syntax, remove them from the value; keep them if part of the intended filename. No alternate path was attempted.")
            #expect(!rejected.contains(targetMarker), "The other path must not have been listed")
        }
        let exactAbsolute = await executor.execute(WebToolCall(name: "list_dir", arguments: ["path": target.path]))
        #expect(exactAbsolute == targetMarker)
        let exactLiteral = await executor.execute(WebToolCall(name: "list_dir", arguments: ["path": quotedDirectoryName]))
        #expect(exactLiteral == literalMarker)
        let ordinaryMissing = await executor.execute(WebToolCall(name: "list_dir", arguments: ["path": "missing"]))
        #expect(ordinaryMissing == "error: cannot list missing")
        let quotedRelativeMissing = await executor.execute(WebToolCall(name: "list_dir", arguments: ["path": #""missing""#]))
        #expect(quotedRelativeMissing == #"error: cannot list "missing""#)
    }

    @Test("Correcting literal quote syntax does not authorize an external directory")
    func correctedExternalPathStillRequiresApproval() async throws {
        let fm = FileManager.default
        let root = try makePrivateRoot(using: fm)
        defer {
            // The uniquely created synthetic container owns both directories.
            try? fm.removeItem(at: root)
        }
        let project = root.appendingPathComponent("project", isDirectory: true)
        let outside = root.appendingPathComponent("outside dir", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: false)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let projectMarker = "SYNTHETIC_PROJECT_MARKER"
        let outsideMarker = "SYNTHETIC_OUTSIDE_MARKER"
        try Data().write(to: project.appendingPathComponent(projectMarker))
        try Data().write(to: outside.appendingPathComponent(outsideMarker))

        let executor = ProjectWebToolExecutor(
            projectRoot: project.path, accessLevel: .askBeforeChanges,
            homeDirectory: root,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root))
        )
        let corrected = WebToolCall(name: "list_dir", arguments: ["path": outside.path])
        #expect(WebToolAccessGate.permission(for: corrected, accessLevel: .askBeforeChanges,
                                             projectRoot: project.path) == .requireApproval)
        for quote in ["\"", "'"] {
            let raw = quote + outside.path + quote
            let malformed = WebToolCall(name: "list_dir", arguments: ["path": raw])
            #expect(WebToolAccessGate.permission(for: malformed, accessLevel: .askBeforeChanges,
                                                 projectRoot: project.path) == .allow)
            let feedback = await executor.execute(malformed)
            #expect(feedback == "error: cannot list \(raw)\nThe supplied path value contains literal surrounding quotes. If they were only syntax, remove them from the value; keep them if part of the intended filename. No alternate path was attempted.")
            #expect(!feedback.contains(outsideMarker))
            // A later, separately submitted correction must pass the same
            // real gate; the hint cannot become an implicit approval.
            let denied = await executor.execute(corrected)
            #expect(denied == "list_dir requires approval to access \(outside.path), which is outside the project folder \(project.path); not executed. Ask the user to allow that folder, or work inside \(project.path).")
            #expect(!denied.contains(outsideMarker))
            #expect(!denied.contains("No alternate path was attempted."))
        }
        let permitted = await executor.execute(WebToolCall(name: "list_dir", arguments: ["path": project.path]))
        #expect(permitted == projectMarker)
    }

    /// - Input: the test's filesystem manager.
    /// - Output: a unique test-only, owner-private system temporary directory.
    /// - What: avoid HOME, a real project path, and inherited application state.
    /// - Dependencies: FileManager, URL, UUID.
    private func makePrivateRoot(using manager: FileManager) throws -> URL {
        #if os(macOS)
        let temporaryBase = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        #else
        let temporaryBase = URL(fileURLWithPath: "/tmp", isDirectory: true)
        #endif
        let directory = temporaryBase.appendingPathComponent("mycoder-quoted-path-" + UUID().uuidString,
                                                               isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        return directory
    }
}
