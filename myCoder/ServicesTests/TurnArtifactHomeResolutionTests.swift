import Foundation
import Testing
import MyCoderCore
import MyCoderServices

@Suite("Reported artifact shell-home resolution")
struct TurnArtifactHomeResolutionTests {
    private let root = "/proj"

    private func toolCall(_ name: String, _ args: String, result: String? = "ok") -> MessagePartContent {
        .toolCall(name: name, args: args, result: result, callID: UUID().uuidString)
    }

    @Test("Direct reported files and rejected shell receipts never resolve shell HOME")
    func nonShellReportsDoNotReadHome() {
        var homeReads = 0
        func home() -> String {
            homeReads += 1
            return "/hypothetical-home"
        }
        let parts: [MessagePartContent] = [
            toolCall("write_file", #"{"path":"out.html"}"#),
            toolCall("edit_file", #"{"path":"gone.html"}"#),
            toolCall("apply_patch", #"{"path":"patched.md"}"#),
            toolCall("run_command", #"{"command":"touch ~/failed.txt"}"#, result: "(exit 1)"),
            toolCall("run_command", #"{"command":"touch ~/pending.txt"}"#, result: nil),
            toolCall("run_command", #"{"other":"no command"}"#, result: "(exit 0)"),
        ]
        let found = TurnArtifactsLogic.artifacts(from: parts, projectRoot: root,
            homeDirectory: home(), fileExists: { _ in true })
        #expect(found.map(\.path) == ["out.html", "gone.html", "patched.md"])
        #expect(homeReads == 0)
    }

    @Test("Successful shell reports preserve exact supplied HOME and snapshot it once")
    func successfulShellReportsResolveHomeOnce() {
        var homeReads = 0
        func home() -> String {
            homeReads += 1
            return homeReads == 1 ? "/first-shell-home" : "/unexpected-second-home"
        }
        let parts: [MessagePartContent] = [
            toolCall("write_file", #"{"path":"local.html"}"#),
            toolCall("run_command", #"{"command":"touch ~/one.txt"}"#, result: "(exit 0)"),
            toolCall("run_command", #"{"command":"touch ~/two.txt"}"#, result: "(exit 0)"),
        ]
        let found = TurnArtifactsLogic.artifacts(from: parts, projectRoot: root,
            homeDirectory: home(), fileExists: { _ in true })
        #expect(found.map(\.path) == ["local.html", "/first-shell-home/one.txt", "/first-shell-home/two.txt"])
        #expect(homeReads == 1)
    }
}
