import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderServicesExecution

@Suite("Project template lifecycle and owned reads")
struct ExecutionFileLifecycleTests {
    private typealias Commands = CommandFileManager

    private final class MemoryDisabledCommands: CommandDisabledStateStore {
        private var names: [String] = []
        func disabledCommandNames() -> [String] { names }
        func replaceDisabledCommandNames(_ names: [String]) { self.names = names }
    }

    @Test @MainActor func enabledStateFollowsFilenameAndDeleteClearsDisabledFlag() throws {
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let home = fixture.root
            let defaults = MemoryDisabledCommands()
            let independent = MemoryDisabledCommands()
            let path = Commands.fileURL(name: "z", homeDirectory: home)
            #expect(Commands.load(homeDirectory: home, defaults: defaults).isEmpty)
            #expect(Commands.frontmatter(of: path).name == nil)
            #expect(Commands.body(of: path).isEmpty)
            try Commands.create(name: " /z ", description: "original", template: "{{input}} / {{argument}}", homeDirectory: home)
            try Commands.create(name: "a", description: "", template: "second", homeDirectory: home)
            #expect(Commands.frontmatter(of: path).description == "original")
            #expect(Commands.body(of: path) == "{{input}} / {{argument}}")
            #expect(Commands.templateBody(named: "z", argument: "{{input}}", homeDirectory: home) == "{{input}} / {{input}}")
            #expect(Commands.load(homeDirectory: home, defaults: defaults).map(\.name) == ["a","z"])
            #expect(Commands.isAvailable(name: "z", path: path.path, homeDirectory: home, isEnabled: { $0 == "z" }))
            #expect(!Commands.toggleEnabled(name: "z", defaults: defaults))
            #expect(Commands.load(homeDirectory: home, defaults: defaults).last?.isEnabled == false)
            #expect(!Commands.isDisabled("z", defaults: independent))
            #expect(Commands.load(homeDirectory: home, defaults: independent).last?.isEnabled == true)
            #expect(Commands.toggleEnabled(name: "z", defaults: defaults))
            #expect(Commands.load(homeDirectory: home, defaults: defaults).last?.isEnabled == true)
            try Commands.update(from: "z", name: "b", description: "", template: "new", homeDirectory: home)
            #expect(Commands.templateBody(named: "z", argument: "", homeDirectory: home) == nil)
            #expect(Commands.templateBody(named: "b", argument: "", homeDirectory: home) == "new")
            Commands.setEnabled("b", enabled: false, defaults: defaults)
            Commands.setEnabled("b", enabled: true, defaults: defaults)
            #expect(!Commands.isDisabled("b", defaults: defaults))
            Commands.setEnabled("b", enabled: false, defaults: defaults)
            #expect(try Commands.delete(named: "b", homeDirectory: home, defaults: defaults))
            #expect(!Commands.isDisabled("b", defaults: defaults))
            #expect(try !Commands.delete(named: "b", homeDirectory: home, defaults: defaults))
        }
    }

    @Test func rejectedRenameOrDuplicatePreservesOriginalContents() throws {
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let home = fixture.root
            for name in ["red","blue"] {
                try Commands.create(name: name, description: "", template: name, homeDirectory: home)
            }
            #expect(throws: CommandFileError.invalidName) {
                try Commands.create(name: "..", description: "", template: "", homeDirectory: home)
            }
            #expect(throws: CommandFileError.duplicate("red")) {
                try Commands.create(name: "red", description: "", template: "", homeDirectory: home)
            }
            #expect(throws: CommandFileError.duplicate("blue")) {
                try Commands.update(from: "red", name: "blue", description: "", template: "", homeDirectory: home)
            }
            #expect(throws: CommandFileError.notFound("other")) {
                try Commands.update(from: "other", name: "blue", description: "", template: "", homeDirectory: home)
            }
            for name in ["red","blue"] {
                #expect(Commands.templateBody(named: name, argument: "", homeDirectory: home) == name)
            }
            for error in [CommandFileError.invalidName, .duplicate("red"), .notFound("other")] {
                #expect(error.errorDescription?.isEmpty == false)
            }
        }
    }

    @Test func swappedTemplateIsNotPublishedAndInvalidHeadersStayLiteral() throws {
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let home = fixture.root
            try Commands.create(name: "entry", description: "", template: "test", homeDirectory: home)
            let path = Commands.fileURL(name: "entry", homeDirectory: home)
            let literal = "---\nname: wrong\nunknown: skip"
            let result = OwnedCommandTemplateReader.read(name: "entry", homeDirectory: home) {
                try literal.write(to: path, atomically: true, encoding: .utf8)
            }
            #expect(result == nil)
            #expect(Commands.frontmatter(of: path).name == nil)
            #expect(Commands.body(of: path) == literal)
            try "plain".write(to: path, atomically: true, encoding: .utf8)
            #expect(Commands.frontmatter(of: path).name == nil)
            #expect(Commands.body(of: path) == "plain")
            let other = Commands.fileURL(name: "extra", homeDirectory: home)
            try FileManager.default.linkItem(at: path, to: other)
            #expect(Commands.templateBody(named: "entry", argument: "test", homeDirectory: home) == nil)
            #expect(Commands.templateBody(named: "extra", argument: "test", homeDirectory: home) == nil)
        }
    }
}
