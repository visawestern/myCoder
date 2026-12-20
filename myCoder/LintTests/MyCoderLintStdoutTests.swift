import Testing
@testable import MyCoderLint

@Suite("myCoder lint — production stdout")
struct MyCoderLintStdoutTests {
    private let appPath = "myCoder/Sources/Storage/Sample.swift"

    @Test func reportsDirectAndSwiftQualifiedCalls() {
        let source = """
        print("first")
        Swift.print(
            "second"
        )
        Swift /* between tokens */ . /* still code */ print("third")
        """
        let violations = LintRules.appStdoutCalls(path: appPath, source: source)
        #expect(violations.map(\.line) == [1, 2, 5])
        #expect(violations.allSatisfy { $0.rule == "app-stdout-print" && $0.path == appPath })
        #expect(!LintRules.warningRules.contains("app-stdout-print"))
    }

    @Test func commentsAndOrdinaryRawMultilineLiteralsAreMasked() {
        let source = ##"""
        /// print("doc")
        let note = "print(\"not code\")" // Swift.print("not code")
        let raw = #"plain " Swift.print("raw literal data") " text"#
        let multiline = """
        print("literal line")
        """
        let rawMultiline = #"""
        Swift.print("raw multiline body")
        """#
        /* print("outer") /* nested */ Swift.print("still outer") */
        let ok = 1 /* Swift.print("inline") */ + 2
        /* opening
           print("continued comment")
        */ print("real call")
        """##
        #expect(LintRules.appStdoutCalls(path: appPath, source: source).map(\.line) == [14])
    }

    @Test func interpolatedCodeIsCheckedWithoutMatchingItsStringContents() {
        let source = ##"""
        let literalOnly = "text \(makeValue("print(not code)"))"
        let ordinary = "text \(Swift.print("one"))"
        let raw = #"text \#(print("two")) not code print(raw text)"#
        let multi = """
        \(print("three"))
        """
        """##
        #expect(LintRules.appStdoutCalls(path: appPath, source: source).map(\.line) == [2, 3, 5])
    }

    @Test func customQualifiedMembersDeclarationsAndLoggerWrappersAreNotStdoutSpelling() {
        let source = """
        func print(_ value: String) {}
        driver.print("member")
        self.print("member")
        someNamespace.Swift.print("not the Swift module")
        AppLog.append("print(is not called)")
        let fingerprint = fingerprint("independent identifier")
        debugPrint("separate API; not the book check")
        """
        #expect(LintRules.appStdoutCalls(path: appPath, source: source).isEmpty)
    }

    @Test func regexLiteralTextDoesNotHideNormalCodeOrTriggerFalseReports() {
        let source = ##"""
        let regex = #/example Swift.print(data)/#
        let multilineRegex = #/
            print(something)
        /#
        let bare = /print(sample)/
        let n = 20 / calculate() / 2
        print("real after division")
        """##
        #expect(LintRules.appStdoutCalls(path: appPath, source: source).map(\.line) == [7])
    }

    @Test func lintCliAndToolScriptsKeepTheirIntentionalStdout() {
        let cli = "print(\"tool output\")"
        for path in ["myCoder/Lint/main.swift", "scripts/report.swift", "myCoder/StorageTests/Fixture.swift"] {
            #expect(LintRules.appStdoutCalls(path: path, source: cli).isEmpty)
        }
    }
}
