import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
@testable import MyCoderServicesExecution

@MainActor
@Suite("Command file manager CRUD", .serialized)
struct CommandFileManagerTests {

    private func makeTempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-commands-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func sanitizeNameKeepsSafeCharacters() {
        #expect(CommandFileManager.sanitized(name: "my-command_2") == "my-command_2")
        #expect(CommandFileManager.sanitized(name: "bad/name!") == "badname")
    }

    @Test func renderWritesFrontmatterAndBody() {
        let rendered = CommandFileManager.render(name: "summarize", description: "Do a thing", template: "Summarize the current diff.\n{{input}}")
        #expect(rendered.hasPrefix("---\nname: summarize\ndescription: Do a thing\n---\n"))
        #expect(rendered.contains("Summarize the current diff."))
    }

    @Test func createThenLoadReturnsEntryWithFrontmatter() throws {
        let defaults = TestDefaults(#function)
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try CommandFileManager.create(name: "deploy", description: "Deploy to staging", template: "Deploy the app to staging with {{input}}", homeDirectory: home)

        let loaded = CommandFileManager.load(homeDirectory: home, defaults: defaults)
        #expect(loaded.count == 1)
        #expect(loaded[0].name == "deploy")
        #expect(loaded[0].description == "Deploy to staging")
        #expect(loaded[0].isEnabled)
    }

    @Test func duplicateCreateThrows() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try CommandFileManager.create(name: "deploy", description: "", template: "x", homeDirectory: home)
        #expect(throws: CommandFileError.duplicate("deploy")) {
            try CommandFileManager.create(name: "deploy", description: "", template: "x", homeDirectory: home)
        }
    }

    @Test func updateRenamesFileAndRewritesContent() throws {
        let defaults = TestDefaults(#function)
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try CommandFileManager.create(name: "old", description: "Old desc", template: "Old body", homeDirectory: home)

        try CommandFileManager.update(from: "old", name: "new", description: "New desc", template: "New body", homeDirectory: home)

        let loaded = CommandFileManager.load(homeDirectory: home, defaults: defaults)
        #expect(loaded.count == 1)
        #expect(loaded[0].name == "new")
        #expect(loaded[0].description == "New desc")
        let body = CommandFileManager.body(of: URL(fileURLWithPath: loaded[0].path))
        #expect(body == "New body")
    }

    @Test func updateMissingFileThrows() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(throws: CommandFileError.notFound("ghost")) {
            try CommandFileManager.update(from: "ghost", name: "new", description: "", template: "x", homeDirectory: home)
        }
    }

    @Test func deleteRemovesFile() throws {
        let defaults = TestDefaults(#function)
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try CommandFileManager.create(name: "gone", description: "", template: "x", homeDirectory: home)
        let deleted = try CommandFileManager.delete(named: "gone", homeDirectory: home, defaults: defaults)
        #expect(deleted)
        #expect(CommandFileManager.load(homeDirectory: home, defaults: defaults).isEmpty)
    }

    @Test func toggleEnabledPersistsState() throws {
        let defaults = TestDefaults(#function)
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let name = "flaky-\(UUID().uuidString.prefix(8))"
        try CommandFileManager.create(name: name, description: "", template: "x", homeDirectory: home)

        let newState = CommandFileManager.toggleEnabled(name: name, defaults: defaults)
        #expect(!newState)
        let loaded = CommandFileManager.load(homeDirectory: home, defaults: defaults)
        #expect(loaded[0].isEnabled == false)
        // Toggle back on.
        #expect(CommandFileManager.toggleEnabled(name: name, defaults: defaults))
    }

    @Test func disabledCommandsExcludedFromRegistry() throws {
        let defaults = TestDefaults(#function)
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let name = "shipit-\(UUID().uuidString.prefix(8))"
        try CommandFileManager.create(name: name, description: "", template: "Ship it", homeDirectory: home)
        CommandFileManager.setEnabled(name, enabled: false, defaults: defaults)

        let entries = CommandFileManager.load(homeDirectory: home, defaults: defaults)
        let all = SlashCommandRegistry.allCommands(custom: entries)
        #expect(all.contains { $0.name == name } == false)
    }

    @Test func loadUsesFilenameWhenFrontmatterIsAbsentAndSortsByName() throws {
        let defaults = TestDefaults(#function)
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = CommandFileManager.commandsDirectory(homeDirectory: home)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "plain body".write(to: dir.appendingPathComponent("zeta.md"), atomically: true, encoding: .utf8)
        try "plain body".write(to: dir.appendingPathComponent("Alpha.md"), atomically: true, encoding: .utf8)

        let loaded = CommandFileManager.load(homeDirectory: home, defaults: defaults)
        #expect(loaded.map(\.name) == ["Alpha", "zeta"])
    }

    @Test func frontmatterWithUnknownKeyAndNoClosingBlockIsIgnored() {
        let partial = "---\nname: keep\nauthor: somebody\ndescription: dropped"
        let (name, description) = CommandFileManager.frontmatter(in: partial)
        #expect(name == nil)
        #expect(description == nil)
        #expect(CommandFileManager.body(in: partial) == partial)
    }

    @Test func templateBodyReturnsNilForEmptyBody() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = CommandFileManager.commandsDirectory(homeDirectory: home)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "---\nname: empty\n---\n".write(
            to: CommandFileManager.fileURL(name: "empty", homeDirectory: home),
            atomically: true, encoding: .utf8)
        #expect(CommandFileManager.templateBody(named: "empty", argument: "x", homeDirectory: home) == nil)
    }

    @Test func invalidNamesAndDuplicatesThrowHonestErrors() throws {
        let defaults = TestDefaults(#function)
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(throws: CommandFileError.invalidName) {
            try CommandFileManager.create(name: "!!!", description: "", template: "x", homeDirectory: home)
        }
        try CommandFileManager.create(name: "first", description: "", template: "x", homeDirectory: home)
        #expect(throws: CommandFileError.duplicate("first")) {
            try CommandFileManager.create(name: "first", description: "", template: "y", homeDirectory: home)
        }
        #expect(throws: CommandFileError.invalidName) {
            try CommandFileManager.update(from: "first", name: "???", description: "", template: "x", homeDirectory: home)
        }
        try CommandFileManager.create(name: "second", description: "", template: "x", homeDirectory: home)
        #expect(throws: CommandFileError.duplicate("second")) {
            try CommandFileManager.update(from: "first", name: "second", description: "", template: "x", homeDirectory: home)
        }
        #expect(try CommandFileManager.delete(named: "never-created", homeDirectory: home, defaults: defaults) == false)
        #expect(CommandFileError.invalidName.errorDescription?.contains("empty or contains unsupported") == true)
        #expect(CommandFileError.duplicate("x").errorDescription?.contains("/x") == true)
        #expect(CommandFileError.notFound("x").errorDescription?.contains("/x") == true)
    }

    @Test func setEnabledBothDirections() {
        let defaults = TestDefaults(#function)
        let name = "toggle-\(UUID().uuidString.prefix(8))"
        CommandFileManager.setEnabled(name, enabled: false, defaults: defaults)
        #expect(CommandFileManager.isDisabled(name, defaults: defaults))
        CommandFileManager.setEnabled(name, enabled: true, defaults: defaults)
        #expect(!CommandFileManager.isDisabled(name, defaults: defaults))
        CommandFileManager.setEnabled(name, enabled: false, defaults: defaults)
        #expect(CommandFileManager.toggleEnabled(name: name, defaults: defaults))
        CommandFileManager.setEnabled(name, enabled: true, defaults: defaults)
    }

    @Test func deleteClearsOnlyTheSuppliedDomain() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let firstDefaults = TestDefaults(#function)
        let secondDefaults = TestDefaults(#function)
        let name = "temporary-command"
        let other = "another-command"
        try CommandFileManager.create(name: name, description: "", template: "local fixture", homeDirectory: home)

        CommandFileManager.setEnabled(name, enabled: false, defaults: firstDefaults)
        CommandFileManager.setEnabled(other, enabled: false, defaults: firstDefaults)
        #expect(CommandFileManager.load(homeDirectory: home, defaults: firstDefaults).first?.isEnabled == false)
        #expect(CommandFileManager.load(homeDirectory: home, defaults: secondDefaults).first?.isEnabled == true)

        CommandFileManager.setEnabled(name, enabled: false, defaults: secondDefaults)
        #expect(try CommandFileManager.delete(named: name, homeDirectory: home, defaults: firstDefaults))
        #expect(!CommandFileManager.isDisabled(name, defaults: firstDefaults))
        #expect(CommandFileManager.isDisabled(other, defaults: firstDefaults))
        #expect(CommandFileManager.isDisabled(name, defaults: secondDefaults))
    }

    @Test func frontmatterParsingHandlesQuotesAndMissingBlock() {
        let withQuotes = "---\nname: \"q\"\ndescription: 'single'\n---\nBody"
        let (name, desc) = CommandFileManager.frontmatter(in: withQuotes)
        #expect(name == "q")
        #expect(desc == "single")

        let noBlock = "no frontmatter here"
        let (n2, d2) = CommandFileManager.frontmatter(in: noBlock)
        #expect(n2 == nil)
        #expect(d2 == nil)
    }

    @Test func bodyStripsFrontmatter() {
        let content = "---\nname: x\n---\n\nActual template line one\nline two"
        #expect(CommandFileManager.body(in: content) == "Actual template line one\nline two")
        #expect(CommandFileManager.body(in: "plain body") == "plain body")
    }

    @Test func templateBodySubstitutesInputPlaceholder() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try CommandFileManager.create(name: "greet", description: "", template: "Say hello to {{input}}", homeDirectory: home)

        let injected = CommandFileManager.templateBody(named: "greet", argument: "Alice", homeDirectory: home)
        #expect(injected == "Say hello to Alice")
    }

    @Test func expandsOnlyOriginalTemplatePlaceholders() throws {
        let home = try makeTempHome()
        defer { do { try FileManager.default.removeItem(at: home) } catch { Issue.record(error) } }
        try CommandFileManager.create(name: "describe-topic", description: "",
            template: "Input: {{input}}. Again: {{argument}}. Unrelated: {{other}}.",
            homeDirectory: home)

        let argument = "literal {{argument}} and {{input}}"
        let filled = CommandFileManager.templateBody(named: "describe-topic", argument: argument, homeDirectory: home)
        #expect(filled == "Input: \(argument). Again: \(argument). Unrelated: {{other}}.")
        let empty = CommandFileManager.templateBody(named: "describe-topic", argument: "", homeDirectory: home)
        #expect(empty == "Input: . Again: . Unrelated: {{other}}.")
    }

    @Test func bodyPreservesMarkdownSeparatorsAfterFrontmatter() {
        let content = "---\nname: fixture\n---\n\nBefore\n---\nAfter\n  ---  \nLast"
        #expect(CommandFileManager.body(in: content) == "Before\n---\nAfter\n  ---  \nLast")
    }

    @Test func templateBodyPreservesLiteralArgumentBytesAtBothEdges() throws {
        let home = try makeTempHome()
        defer { do { try FileManager.default.removeItem(at: home) } catch { Issue.record(error) } }
        try CommandFileManager.create(name: "literal-topic", description: "",
            template: "{{input}}\n---\n{{argument}}", homeDirectory: home)
        let argument = "  first {{argument}}\n\tsecond  "
        let actual = try #require(CommandFileManager.templateBody(
            named: "literal-topic", argument: argument, homeDirectory: home))
        #expect(actual.utf8.elementsEqual((argument + "\n---\n" + argument).utf8))
    }

    @Test func templateBodyReturnsNilForMissingCommand() {
        let home = FileManager.default.temporaryDirectory
        let injected = CommandFileManager.templateBody(named: "not-there", argument: "", homeDirectory: home)
        #expect(injected == nil)
    }
}

@MainActor
@Suite("Slash command executor custom template injection")
struct SlashCommandExecutorCustomTests {

    @Test func customCommandInjectsTemplateBody() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-exec-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try CommandFileManager.create(name: "deploy", description: "", template: "Deploy the app to staging: {{input}}", homeDirectory: home)

        let custom = SlashCommand(id: "custom.1", name: "deploy", description: "",
            kind: .custom(path: CommandFileManager.fileURL(name: "deploy", homeDirectory: home).path), icon: "terminal")
        let executor = SlashCommandExecutor(hasGitRepo: false, commands: [custom], homeDirectory: home,
                                             customIsEnabled: { _ in true }, recordUsage: { _ in })
        let action = executor.execute("/deploy production")
        #expect(action == .injectInstruction("Deploy the app to staging: production"))
    }

    @Test func customCommandWithoutTemplateCannotSubmitRawMarker() {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-exec-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let custom = SlashCommand(id: "custom.1", name: "missing", description: "",
            kind: .custom(path: CommandFileManager.fileURL(name: "missing", homeDirectory: home).path), icon: "terminal")
        let executor = SlashCommandExecutor(hasGitRepo: false, commands: [custom], homeDirectory: home,
                                             customIsEnabled: { _ in true }, recordUsage: { _ in })
        let action = executor.execute("/missing arg1")
        #expect(action == .unknownCommand(name: "missing", available: []))
    }

    @Test("Disabled, late-disabled, deleted and mismatched custom entries cannot expand a stale draft")
    func staleCustomTemplate() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-stale-command-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { do { try FileManager.default.removeItem(at: home) } catch { Issue.record(error) } }
        let name = "fixture-topic"
        try CommandFileManager.create(name: name, description: "", template: "Topic {{input}}", homeDirectory: home)
        let path = CommandFileManager.fileURL(name: name, homeDirectory: home).path
        let entry = CommandEntry(id: path, name: name, path: path)
        var disabled = entry
        disabled.isEnabled = false
        let stale = SlashCommandRegistry.allCommands(custom: [entry])
        let disabledSnapshot = SlashCommandRegistry.allCommands(custom: [disabled])
        let exactDraft = "/fixture-topic   first\n\tsecond  "
        let unavailable = SlashCommandAction.unknownCommand(name: name, available: BuiltInSlashCommand.allCases.map(\.name).sorted())
        var usage: [String] = []
        let fromDisabled = SlashCommandExecutor(hasGitRepo: false, commands: disabledSnapshot, homeDirectory: home,
                                                 customIsEnabled: { _ in Issue.record("Disabled row must not be expanded"); return false }, recordUsage: { usage.append($0) })
        #expect(fromDisabled.execute(exactDraft) == unavailable)
        #expect(usage.isEmpty)
        let current = SlashCommandExecutor(hasGitRepo: false, commands: stale, homeDirectory: home,
                                            customIsEnabled: { _ in true }, recordUsage: { usage.append($0) })
        #expect(current.execute(exactDraft) == .injectInstruction("Topic   first\n\tsecond  "))
        #expect(usage == [name])
        let disabledAtSend = SlashCommandExecutor(hasGitRepo: false, commands: stale, homeDirectory: home,
                                                   customIsEnabled: { _ in false }, recordUsage: { usage.append($0) })
        #expect(disabledAtSend.execute(exactDraft) == unavailable)
        var enableChecks = 0
        let disabledDuringRead = SlashCommandExecutor(hasGitRepo: false, commands: stale, homeDirectory: home,
            customIsEnabled: { _ in enableChecks += 1; return enableChecks == 1 }, recordUsage: { usage.append($0) })
        #expect(disabledDuringRead.execute(exactDraft) == unavailable)
        #expect(enableChecks == 2)
        let mismatched = SlashCommand(id: "custom.wrong", name: name, description: "",
            kind: .custom(path: home.appendingPathComponent("different.md").path), icon: "terminal")
        let wrong = SlashCommandExecutor(hasGitRepo: false, commands: [mismatched], homeDirectory: home,
                                          customIsEnabled: { _ in Issue.record("Wrong path must be rejected first"); return true }, recordUsage: { usage.append($0) })
        #expect(wrong.execute(exactDraft) == .unknownCommand(name: name, available: []))
        try FileManager.default.removeItem(atPath: path)
        #expect(current.execute(exactDraft) == unavailable)
        let unrelated = home.appendingPathComponent("synthetic-other.txt")
        try Data("unrelated synthetic text".utf8).write(to: unrelated)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: unrelated.path)
        #expect(current.execute(exactDraft) == unavailable)
        // A command directory alias is also unavailable, even when the target
        // contains a same-named file. Every path is inside this synthetic home.
        let commandsDirectory = CommandFileManager.commandsDirectory(homeDirectory: home)
        try FileManager.default.removeItem(atPath: path)
        try FileManager.default.removeItem(at: commandsDirectory)
        let unrelatedDirectory = home.appendingPathComponent("synthetic-other-directory")
        try FileManager.default.createDirectory(at: unrelatedDirectory, withIntermediateDirectories: false)
        try Data("unrelated synthetic template".utf8).write(to: unrelatedDirectory.appendingPathComponent(name + ".md"))
        try FileManager.default.createSymbolicLink(at: commandsDirectory, withDestinationURL: unrelatedDirectory)
        #expect(current.execute(exactDraft) == unavailable)
        #expect(usage == [name])
    }

    @Test func builtInCommandStillResolves() {
        let executor = SlashCommandExecutor(hasGitRepo: true, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        let action = executor.execute("/context")
        #expect(action == .showContext)
    }
}
