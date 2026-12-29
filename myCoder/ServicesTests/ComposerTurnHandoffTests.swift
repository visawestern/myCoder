import Foundation
import Synchronization
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderServicesExecution

@MainActor
@Suite("Explicit instruction composer-to-turn handoff", .serialized, .timeLimit(.minutes(1)))
struct ComposerTurnHandoffTests {
    @Test("All five targeted built-ins carry literal arguments, attachments and initiating chat only on explicit handoff")
    func targetedInstructionReceipt() async throws {
        let literal = "  first {{argument}}\n\tsecond  "
        let files = [FileInfo(name: "fixture.swift", type: .swift, path: "/synthetic/fixture.swift")]
        let images = [ClipboardImage(base64: "c3ludGhldGlj", mimeType: "image/png")]
        let executor = SlashCommandExecutor(hasGitRepo: false, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        for command in [BuiltInSlashCommand.explain, .fix, .refactor, .document, .debug] {
            let invocation = "/" + command.name + "\n" + literal
            guard case .injectInstruction(let instruction) = executor.execute(invocation) else {
                Issue.record("Expected the actual built-in instruction")
                continue
            }
            let decision = ComposerInstructionPreparation.decide(instruction: instruction, builtIn: command,
                parsed: SlashCommandRegistry.parse(invocation), files: files, images: images)
            guard case .ready(let text) = decision else { Issue.record("Expected targeted instruction"); continue }
            #expect(text.utf8.suffix(literal.utf8.count).elementsEqual(literal.utf8))
            let captured = Mutex<[ComposerTurnHandoff]>([])
            var visibleChat = "fixture-a"
            let outgoing = ComposerTurnHandoff(text: text, files: files, images: images,
                                                sessionID: visibleChat, includeGuide: false)
            #expect(captured.withLock { $0.isEmpty }, "Preparation alone is not transport delivery")
            visibleChat = "fixture-b"
            let submitted = await outgoing.deliver { payload in captured.withLock { $0.append(payload) } }
            let calls = captured.withLock { $0 }
            #expect(submitted && calls.count == 1 && visibleChat == "fixture-b")
            let received = try #require(calls.first)
            #expect(received.sessionID == "fixture-a" && received.includeGuide == false)
            #expect(received.text.utf8.elementsEqual(text.utf8))
            #expect(received.files.map(\.id) == files.map(\.id))
            #expect(received.files.map(\.name) == files.map(\.name))
            #expect(received.files.map(\.path) == files.map(\.path))
            #expect(received.files.map(\.type) == files.map(\.type))
            #expect(received.images.map(\.id) == images.map(\.id))
            #expect(received.images.map(\.base64) == images.map(\.base64))
            #expect(received.images.map(\.mimeType) == images.map(\.mimeType))
        }
    }

    @Test("Targetless built-ins return the same hint; either kind of attachment supplies a valid target")
    func attachmentOnlyAndNoTarget() async throws {
        let executor = SlashCommandExecutor(hasGitRepo: false, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        let file = FileInfo(name: "fixture.swift", type: .swift, path: "/synthetic/fixture.swift")
        let image = ClipboardImage(base64: "c3ludGhldGlj")
        let captured = Mutex<[ComposerTurnHandoff]>([])
        for command in [BuiltInSlashCommand.explain, .fix, .refactor, .document, .debug] {
            let invocation = "/" + command.name + " "
            guard case .injectInstruction(let instruction) = executor.execute(invocation) else {
                Issue.record("Expected the actual built-in instruction")
                continue
            }
            let parsed = SlashCommandRegistry.parse(invocation)
            let before = captured.withLock { $0.count }
            let empty = ComposerInstructionPreparation.decide(instruction: instruction, builtIn: command,
                parsed: parsed, files: [], images: [])
            // Exercise the actual decision: a regression to .ready would
            // reach this fake delivery and make the no-target assertion fail.
            if case .ready(let text) = empty {
                let invalid = ComposerTurnHandoff(text: text, files: [], images: [],
                                                  sessionID: "fixture-a", includeGuide: nil)
                await invalid.deliver { payload in captured.withLock { $0.append(payload) } }
            }
            #expect(empty == .needsTarget(command))
            #expect(captured.withLock { $0.count } == before)
            for (files, images) in [([file], [ClipboardImage]()), ([FileInfo](), [image])] {
                let target = ComposerInstructionPreparation.decide(instruction: instruction, builtIn: command,
                    parsed: parsed, files: files, images: images)
                guard case .ready(let text) = target else { Issue.record("Attachment is a target"); continue }
                let handoff = ComposerTurnHandoff(text: text, files: files, images: images,
                                                  sessionID: "fixture-a", includeGuide: nil)
                let submitted = await handoff.deliver { payload in captured.withLock { $0.append(payload) } }
                #expect(submitted)
                let last = captured.withLock { $0.last }
                let receipt = try #require(last)
                #expect(receipt.files.map(\.id) == files.map(\.id))
                #expect(receipt.images.map(\.id) == images.map(\.id))
                #expect(receipt.text.utf8.elementsEqual(instruction.utf8))
            }
            #expect(captured.withLock { $0.count } == before + 2)
        }
        #expect(captured.withLock { $0.count } == 10)
    }

    @Test("Explicit custom template uses the same literal handoff; canceled delivery reaches no fake")
    func customInstructionAndCancellation() async throws {
        try #require(TestRunDetector.isRunningTests)
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-targeted-handoff-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { do { try FileManager.default.removeItem(at: home) } catch { Issue.record(error) } }
        let name = "fixture-topic"
        try CommandFileManager.create(name: name, description: "", template: "Topic {{input}}", homeDirectory: home)
        let path = CommandFileManager.fileURL(name: name, homeDirectory: home).path
        let resolved = SlashCommandRegistry.allCommands(custom: [CommandEntry(id: path, name: name, path: path)])
        let executor = SlashCommandExecutor(hasGitRepo: false, commands: resolved, homeDirectory: home,
                                            customIsEnabled: { _ in true }, recordUsage: { _ in })
        let literal = "  custom\n\targument  "
        let invocation = "/" + name + " " + literal
        guard case .injectInstruction(let instruction) = executor.execute(invocation) else {
            Issue.record("Expected enabled custom template")
            return
        }
        let files = [FileInfo(name: "fixture.swift", type: .swift, path: "/synthetic/fixture.swift")]
        let images = [ClipboardImage(base64: "c3ludGhldGlj")]
        let decision = ComposerInstructionPreparation.decide(instruction: instruction, builtIn: nil,
            parsed: SlashCommandRegistry.parse(invocation), files: files, images: images)
        guard case .ready(let text) = decision else { Issue.record("Expected custom target"); return }
        #expect(text.utf8.elementsEqual(("Topic " + literal).utf8))
        let outgoing = ComposerTurnHandoff(text: text, files: files, images: images,
                                            sessionID: "fixture-a", includeGuide: true)
        let captured = Mutex<[ComposerTurnHandoff]>([])
        let cancelled = Task { @MainActor in
            await outgoing.deliver { payload in captured.withLock { $0.append(payload) } }
        }
        cancelled.cancel()
        let canceledDelivery = await cancelled.value
        #expect(!canceledDelivery && captured.withLock { $0.isEmpty })
        let submitted = await outgoing.deliver { payload in captured.withLock { $0.append(payload) } }
        let calls = captured.withLock { $0 }
        #expect(submitted && calls.count == 1)
        let receipt = try #require(calls.first)
        #expect(receipt.sessionID == "fixture-a" && receipt.includeGuide == true)
        #expect(receipt.text.utf8.elementsEqual(text.utf8))
        #expect(receipt.files.map(\.id) == files.map(\.id))
        #expect(receipt.images.map(\.id) == images.map(\.id))
    }
}
