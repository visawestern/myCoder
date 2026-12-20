import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

@Suite("7.1 · Direct file-write cut note")
struct DirectWriteInterruptionDisplayTests {
    @Test("Direct progress followed by the transport notice logs the cut once and hides its directory")
    func cutFollowedByNotice() throws {
        var timeline: [MessagePartContent] = []
        var last: String?
        let cut = card(cut: true)
        let progress = DirectWriteInterruptionDisplay.progress([cut], in: &timeline, lastNotice: &last)
        #expect(progress.live.isEmpty)
        let line = try #require(progress.console)
        #expect(line.contains("sample.md · 8.0 KB"))
        #expect(!line.contains("PRIVATE-FIXTURE"))
        let echoed = DirectWriteInterruptionDisplay.retainNotice(
            cut.truncatedHeadline, in: &timeline, lastNotice: &last)
        #expect(!echoed)
        #expect(notes(timeline) == [line])
        let repeated = DirectWriteInterruptionDisplay.progress([cut], in: &timeline, lastNotice: &last)
        #expect(repeated.console == nil)
        for notice in ["Retrying", "Back online"] {
            let accepted = DirectWriteInterruptionDisplay.retainNotice(notice, in: &timeline, lastNotice: &last)
            #expect(accepted)
        }
        #expect(notes(timeline) == [line, "ℹ️ Back online"])
    }

    @Test("A combined transport notice keeps warnings for other calls")
    func mixedCutNotice() {
        var timeline: [MessagePartContent] = []
        var last: String?
        let cut = card(cut: true)
        let read = card(tool: "read_file", target: "public.txt", cut: true)
        let result = DirectWriteInterruptionDisplay.progress([cut, read], in: &timeline, lastNotice: &last)
        #expect(result.live == [read])
        let accepted = DirectWriteInterruptionDisplay.retainNotice(
            cut.truncatedHeadline + "\n" + read.truncatedHeadline, in: &timeline, lastNotice: &last)
        #expect(!accepted)
        #expect(notes(timeline).count == 2)
        #expect(notes(timeline).last?.contains("read_file") == true)
        #expect(notes(timeline).joined().contains("PRIVATE-FIXTURE") == false)
    }

    @Test("A cut notice stays before the successful continued answer")
    func continuationRetainsCut() throws {
        var timeline: [MessagePartContent] = [.text("Preparing a file")]
        let live = card(cut: false)
        #expect(DirectWriteInterruptionDisplay.retainNotes(from: [live], in: &timeline) == [live])
        #expect(timeline.count == 1)
        let cut = card(cut: true)
        #expect(DirectWriteInterruptionDisplay.retainNotes(from: [cut], in: &timeline).isEmpty)
        #expect(DirectWriteInterruptionDisplay.retainNotes(from: [cut], in: &timeline).isEmpty)
        #expect(DirectWriteInterruptionDisplay.retainNotes(from: [], in: &timeline).isEmpty)
        let result = AssistantTurnPartsLogic.directTimelineParts(timeline: timeline, answer: "Completed in parts.")
        #expect(result.count == 3)
        let notice = try #require(notes(result).first)
        #expect(notes(result).count == 1)
        #expect(notice.contains("write_file · sample.md · 8.0 KB"))
        #expect(!notice.contains("PRIVATE-FIXTURE-DIRECTORY"))
        #expect(!notice.contains("PRIVATE-FIXTURE-BODY"))
        if case .text(let final)? = result.last {
            #expect(final == "Completed in parts.")
        } else {
            Issue.record("The final answer was not kept after the cut note")
        }
    }

    @Test("Another assistant answer and non-file cards never inherit the cut notice")
    func isolatedMessageAndNonWrites() {
        var first: [MessagePartContent] = []
        var second: [MessagePartContent] = []
        _ = DirectWriteInterruptionDisplay.retainNotes(from: [card(cut: true)], in: &first)
        let readCut = card(tool: "read_file", cut: true)
        #expect(DirectWriteInterruptionDisplay.retainNotes(from: [readCut], in: &second) == [readCut])
        let ordinary = AssistantTurnPartsLogic.directTimelineParts(timeline: second, answer: "Ordinary answer")
        #expect(notes(first).count == 1)
        #expect(notes(second).isEmpty)
        #expect(ordinary.count == 1)
        #expect(notes(ordinary).isEmpty)
    }

    @Test("Both file paths and card previews stay out of summary metadata")
    func boundedSingleLineNotice() throws {
        var timeline: [MessagePartContent] = []
        let windowsPath = "PRIVATE-FIXTURE-DIRECTORY\\sk_fakeFixtureKey0123456789.txt\nNote.md"
        _ = DirectWriteInterruptionDisplay.retainNotes(
            from: [card(tool: "append_file", target: windowsPath, cut: true),
                   card(tool: "edit_file", target: nil, cut: true)], in: &timeline)
        let first = try #require(notes(timeline).first)
        #expect(notes(timeline).count == 2)
        #expect(first.contains("Note.md"))
        #expect(!first.contains("PRIVATE-FIXTURE-DIRECTORY"))
        #expect(!first.contains("PRIVATE-FIXTURE-BODY"))
        #expect(!first.contains("fakeFixtureKey0123456789"))
        #expect(!first.contains("\n"))
        let second = try #require(notes(timeline).last)
        #expect(second.hasPrefix("🔧 edit_file · 8.0 KB"))
    }

    private func card(tool: String = "write_file",
                      target: String? = "/PRIVATE-FIXTURE-DIRECTORY/sample.md", cut: Bool) -> StreamingToolCard {
        StreamingToolCard(toolName: tool, target: target, bytes: 8192, elapsed: 7,
                          preview: "PRIVATE-FIXTURE-BODY", truncatedByLimit: cut)
    }

    private func notes(_ parts: [MessagePartContent]) -> [String] {
        parts.compactMap { part in
            if case .orchestratorNote(let text) = part { return text }
            return nil
        }
    }
}
