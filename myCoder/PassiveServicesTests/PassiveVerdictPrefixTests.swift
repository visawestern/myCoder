import Testing
import MyCoderCore
import MyCoderServices

@Suite("Passive verdict presentation prefix")
struct PassiveVerdictPrefixTests {
    private let json = #"{"complete":false,"notDone":["fixture"],"reason":"not finished"}"#

    @Test("Every printable ASCII non-verdict prefix preserves ordinary prose")
    func rejectsPrintablePrefixes() {
        for byte in UInt8(0x21)...UInt8(0x7E) where byte != 0x7B && byte != 0x60 {
            let prefix = String(UnicodeScalar(byte))
            #expect(GoalVerdictPresentationLogic.presentation(in: prefix + json) == nil)
            #expect(GoalVerdictPresentationLogic.presentation(in: prefix + "\u{301}" + json) == nil)
        }
        let ordinary = [
            "Answer text", "## Markdown",
            "Example of JSON: " + json, "  Question: " + json,
            "日本語 " + json, "👩🏽‍💻 " + json, "", "    "
        ]
        for message in ordinary {
            #expect(GoalVerdictPresentationLogic.presentation(in: message) == nil)
        }
    }

    @Test("Whitespace, Unicode spacing and fences retain original valid verdict fields")
    func retainsValidVerdicts() throws {
        for message in [
            json, " \t\n" + json + "\n", "\u{00A0}\u{2003}" + json + "\u{3000}",
            "```json\n" + json + "\n```",
            "\n ```\n" + json + "\n```\t"
        ] {
            let verdict = try #require(GoalVerdictPresentationLogic.presentation(in: message))
            #expect(verdict.complete == false)
            #expect(verdict.notDone == ["fixture"])
            #expect(verdict.reason == "not finished")
        }
        #expect(GoalVerdictPresentationLogic.presentation(in: "`" + json) == nil)
        #expect(GoalVerdictPresentationLogic.presentation(in: #"{"unknown":1}"#) == nil)
        #expect(GoalVerdictPresentationLogic.presentation(in: "「" + json + "」") == nil)
    }
}
