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
        let state = OwnedCommandDisabledStateStore(database: .createInMemory())
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try CommandFileManager.create(name: "deploy", description: "Deploy to staging", template: "Deploy the app to staging with {{input}}", homeDirectory: home)

        let loaded = try CommandFileManager.load(homeDirectory: home, state: state)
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
        let state = OwnedCommandDisabledStateStore(database: .createInMemory())
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try CommandFileManager.create(name: "old", description: "Old desc", template: "Old body", homeDirectory: home)

        try CommandFileManager.update(from: "old", name: "new", description: "New desc", template: "New body",
            homeDirectory: home, state: state)

        let loaded = try CommandFileManager.load(homeDirectory: home, state: state)
        #expect(loaded.count == 1)
        #expect(loaded[0].name == "new")
        #expect(loaded[0].description == "New desc")
        let body = CommandFileManager.body(of: URL(fileURLWithPath: loaded[0].path))
        #expect(body == "New body")
    }

    @Test("Physical filename is the trigger and disabled rename preserves actual owned state, not a frontmatter alias")
    func physicalFilenameAndDisabledRename() throws {
        try #require(TestRunDetector.isRunningTests && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let home = fixture.root
            let db = DatabaseManager.createInMemory()
            let state = OwnedCommandDisabledStateStore(database: db)
            try CommandFileManager.create(name: "physical", description: "", template: "original", homeDirectory: home)
            try CommandFileManager.create(name: "label", description: "", template: "separate command", homeDirectory: home)
            let oldURL = CommandFileManager.fileURL(name: "physical", homeDirectory: home)
            let other = CommandFileManager.fileURL(name: "label", homeDirectory: home)
            let otherBytes = try Data(contentsOf: other)
            try "---\nname: label\ndescription: a display label\n---\noriginal".write(to: oldURL, atomically: true, encoding: .utf8)
            try CommandFileManager.setEnabled("physical", enabled: false, state: state)
            let rows = try CommandFileManager.load(homeDirectory: home, state: state)
            let physical = try #require(rows.first { $0.name == "physical" })
            #expect(physical.frontmatterLabel == "label" && !physical.isEnabled)
            #expect(rows.first { $0.name == "label" }?.isEnabled == true)
            #expect(CommandFileManager.editorContents(name: physical.name, path: physical.path,
                homeDirectory: home)?.template == "original")
            #expect(CommandFileManager.editorContents(name: "label", path: physical.path, homeDirectory: home) == nil)
            try CommandFileManager.update(from: physical.name, name: "renamed", description: "updated", template: "new {{input}}",
                homeDirectory: home, state: state)
            let reloaded = try CommandFileManager.load(homeDirectory: home, state: state)
            let renamed = try #require(reloaded.first { $0.name == "renamed" })
            #expect(renamed.frontmatterLabel == "label" && !renamed.isEnabled)
            #expect(try state.disabledCommandNames() == ["renamed"])
            #expect(!FileManager.default.fileExists(atPath: oldURL.path))
            #expect(try Data(contentsOf: other) == otherBytes)
            let disabledRegistry = SlashCommandRegistry.allCommands(custom: reloaded)
            let denied = SlashCommandExecutor(hasGitRepo: false, commands: disabledRegistry, homeDirectory: home,
                customIsEnabled: { !CommandFileManager.isDisabled($0, state: state) }, recordUsage: { _ in })
            #expect(denied.execute("/renamed x") == .unknownCommand(name: "renamed", available: disabledRegistry.map(\.name).sorted()))
            #expect(denied.execute("/label") == .injectInstruction("separate command"))
            try CommandFileManager.setEnabled("renamed", enabled: true, state: state)
            let enabledRegistry = SlashCommandRegistry.allCommands(custom: try CommandFileManager.load(homeDirectory: home, state: state))
            let allowed = SlashCommandExecutor(hasGitRepo: false, commands: enabledRegistry, homeDirectory: home,
                customIsEnabled: { !CommandFileManager.isDisabled($0, state: state) }, recordUsage: { _ in })
            #expect(allowed.execute("/renamed x") == .injectInstruction("new x"))
            #expect(try CommandFileManager.delete(named: renamed.name, homeDirectory: home, state: state))
            #expect(try Data(contentsOf: other) == otherBytes)
        }
    }

    @Test func updateMissingFileThrows() throws {
        let state = OwnedCommandDisabledStateStore(database: .createInMemory())
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(throws: CommandFileError.notFound("ghost")) {
            try CommandFileManager.update(from: "ghost", name: "new", description: "", template: "x", homeDirectory: home, state: state)
        }
    }

    @Test func deleteRemovesFile() throws {
        let state = OwnedCommandDisabledStateStore(database: .createInMemory())
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try CommandFileManager.create(name: "gone", description: "", template: "x", homeDirectory: home)
        let deleted = try CommandFileManager.delete(named: "gone", homeDirectory: home, state: state)
        #expect(deleted)
        #expect(try CommandFileManager.load(homeDirectory: home, state: state).isEmpty)
    }

    @Test func toggleEnabledPersistsState() throws {
        let state = OwnedCommandDisabledStateStore(database: .createInMemory())
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let name = "flaky-\(UUID().uuidString.prefix(8))"
        try CommandFileManager.create(name: name, description: "", template: "x", homeDirectory: home)

        let newState = try CommandFileManager.toggleEnabled(name: name, state: state)
        #expect(!newState)
        let loaded = try CommandFileManager.load(homeDirectory: home, state: state)
        #expect(loaded[0].isEnabled == false)
        // Toggle back on.
        #expect(try CommandFileManager.toggleEnabled(name: name, state: state))
    }

    @Test func disabledCommandsExcludedFromRegistry() throws {
        let state = OwnedCommandDisabledStateStore(database: .createInMemory())
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let name = "shipit-\(UUID().uuidString.prefix(8))"
        try CommandFileManager.create(name: name, description: "", template: "Ship it", homeDirectory: home)
        try CommandFileManager.setEnabled(name, enabled: false, state: state)

        let entries = try CommandFileManager.load(homeDirectory: home, state: state)
        let all = SlashCommandRegistry.allCommands(custom: entries)
        #expect(all.contains { $0.name == name } == false)
    }

    @Test("Actual command registry and explicit send share the same database owner and refuse stale enabled entries")
    func ownedDatabaseGatesActualCustomSend() throws {
        try #require(TestRunDetector.isRunningTests)
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let db = DatabaseManager.createInMemory()
            let registryOwner = OwnedCommandDisabledStateStore(database: db)
            let settingOwner = OwnedCommandDisabledStateStore(database: db)
            let name = "owned-custom"
            try CommandFileManager.create(name: name, description: "", template: "Read {{input}}", homeDirectory: fixture.root)
            let commands = SlashCommandRegistry.allCommands(custom:
                try CommandFileManager.load(homeDirectory: fixture.root, state: registryOwner))
            let executor = SlashCommandExecutor(hasGitRepo: false, commands: commands, homeDirectory: fixture.root,
                customIsEnabled: { !CommandFileManager.isDisabled($0, state: registryOwner) }, recordUsage: { _ in })
            #expect(executor.execute("/owned-custom exact") == .injectInstruction("Read exact"))
            try CommandFileManager.setEnabled(name, enabled: false, state: settingOwner)
            let current = SlashCommandRegistry.allCommands(custom:
                try CommandFileManager.load(homeDirectory: fixture.root, state: registryOwner))
            #expect(!current.contains { $0.name == name })
            #expect(executor.execute("/owned-custom exact") == .unknownCommand(name: name,
                available: SlashCommandRegistry.builtInCommands.map(\.name).sorted()))
            try CommandFileManager.setEnabled(name, enabled: true, state: settingOwner)
            #expect(executor.execute("/owned-custom exact") == .injectInstruction("Read exact"))
            db.disconnectForReset()
            #expect(executor.execute("/owned-custom exact") == .unknownCommand(name: name,
                available: SlashCommandRegistry.builtInCommands.map(\.name).sorted()))
            #expect(executor.execute("/context") == .showContext)
        }
    }

    @Test func loadUsesFilenameWhenFrontmatterIsAbsentAndSortsByName() throws {
        let state = OwnedCommandDisabledStateStore(database: .createInMemory())
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = CommandFileManager.commandsDirectory(homeDirectory: home)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "plain body".write(to: dir.appendingPathComponent("zeta.md"), atomically: true, encoding: .utf8)
        try "plain body".write(to: dir.appendingPathComponent("Alpha.md"), atomically: true, encoding: .utf8)

        let loaded = try CommandFileManager.load(homeDirectory: home, state: state)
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
        let state = OwnedCommandDisabledStateStore(database: .createInMemory())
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
            try CommandFileManager.update(from: "first", name: "???", description: "", template: "x", homeDirectory: home, state: state)
        }
        try CommandFileManager.create(name: "second", description: "", template: "x", homeDirectory: home)
        #expect(throws: CommandFileError.duplicate("second")) {
            try CommandFileManager.update(from: "first", name: "second", description: "", template: "x", homeDirectory: home, state: state)
        }
        #expect(try CommandFileManager.delete(named: "never-created", homeDirectory: home, state: state) == false)
        #expect(CommandFileError.invalidName.errorDescription?.contains("empty or contains unsupported") == true)
        #expect(CommandFileError.duplicate("x").errorDescription?.contains("/x") == true)
        #expect(CommandFileError.notFound("x").errorDescription?.contains("/x") == true)
    }

    @Test func setEnabledBothDirections() throws {
        let state = OwnedCommandDisabledStateStore(database: .createInMemory())
        let name = "toggle-\(UUID().uuidString.prefix(8))"
        try CommandFileManager.setEnabled(name, enabled: false, state: state)
        #expect(CommandFileManager.isDisabled(name, state: state))
        try CommandFileManager.setEnabled(name, enabled: true, state: state)
        #expect(!CommandFileManager.isDisabled(name, state: state))
        try CommandFileManager.setEnabled(name, enabled: false, state: state)
        #expect(try CommandFileManager.toggleEnabled(name: name, state: state))
        try CommandFileManager.setEnabled(name, enabled: true, state: state)
    }

    @Test func deleteClearsOnlyTheSuppliedDomain() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let firstState = OwnedCommandDisabledStateStore(database: .createInMemory())
        let secondState = OwnedCommandDisabledStateStore(database: .createInMemory())
        let name = "temporary-command"
        let other = "another-command"
        try CommandFileManager.create(name: name, description: "", template: "local fixture", homeDirectory: home)

        try CommandFileManager.setEnabled(name, enabled: false, state: firstState)
        try CommandFileManager.setEnabled(other, enabled: false, state: firstState)
        #expect(try CommandFileManager.load(homeDirectory: home, state: firstState).first?.isEnabled == false)
        #expect(try CommandFileManager.load(homeDirectory: home, state: secondState).first?.isEnabled == true)

        try CommandFileManager.setEnabled(name, enabled: false, state: secondState)
        #expect(try CommandFileManager.delete(named: name, homeDirectory: home, state: firstState))
        #expect(!CommandFileManager.isDisabled(name, state: firstState))
        #expect(CommandFileManager.isDisabled(other, state: firstState))
        #expect(CommandFileManager.isDisabled(name, state: secondState))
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
