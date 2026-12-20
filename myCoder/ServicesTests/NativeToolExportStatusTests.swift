import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Status metadata only: these inert snapshots never invoke a provider or an executor.
@Suite("Native tool status in chat JSON")
struct NativeToolExportStatusTests {
    private let time = Date(timeIntervalSince1970: 0)
    private let ordinaryText = "Проверено 🧪"
    private let marker = "hasIncompleteNativeToolCall"
    private let fixtureArgument = #"{"path":"INERT_DISPLAY_ARGUMENT"#
    private let jsonVariants: [ChatExportVariant] = [.copyFullJSON, .saveJSON]

    private func liveRow(cut: Bool = false) -> Message {
        var message = Message(id: "native-live", role: .assistant, content: "",
                              isStreaming: true, timestamp: time)
        var progress = StreamingToolProgress()
        // Only the existing display parser receives this synthetic text.
        _ = progress.update(text: "", calls: [.init(id: "INERT_CALL_ID", name: "list_dir",
                                                    arguments: fixtureArgument)], cut: cut, now: time)
        message.toolProgress = progress
        return message
    }

    private func raw(_ variant: ChatExportVariant, _ messages: [Message]) -> String? {
        ChatExportLogic.content(for: variant, messages: messages, title: "Fixture", exportedAt: time)
    }

    private func rows(_ variant: ChatExportVariant, _ messages: [Message]) throws -> [[String: Any]] {
        let json = try #require(raw(variant, messages))
        let object = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return try #require(object["messages"] as? [[String: Any]])
    }

    @Test
    func progressOnlyRowSurvivesBothJSONExportsWithoutPayload() throws {
        let active = liveRow()
        #expect(active.toolProgress.cards.count == 1)
        #expect(active.toolProgress.cards.first?.origin == .nativeToolCall)
        for variant in jsonVariants {
            let exported = try rows(variant, [active])
            let row = try #require(exported.first)
            #expect(exported.count == 1)
            #expect(row["state"] as? String == "streaming")
            #expect(row[marker] as? Bool == true)
            #expect(row["partialToolCall"] == nil && row["toolCalls"] == nil)
            let json = try #require(raw(variant, [active]))
            for omitted in ["list_dir", "INERT_DISPLAY_ARGUMENT", "INERT_CALL_ID", "preview", "elapsed", "bytes"] {
                #expect(!json.contains(omitted))
            }
        }
    }

    @Test
    func normalizationCannotDropStatusOrAttachItToOrdinaryReply() throws {
        let ordinary = Message(id: "ordinary-reply", role: .assistant, content: ordinaryText,
                               isFinished: true, timestamp: time)
        let active = liveRow()
        for variant in jsonVariants {
            let exported = try rows(variant, [active, ordinary])
            #expect(exported.count == 2)
            let visibleReply = try #require(exported.first { ($0["text"] ?? $0["content"]) as? String == ordinaryText })
            #expect(visibleReply["state"] as? String == "finished")
            #expect(visibleReply[marker] == nil)
            #expect(exported.filter { $0[marker] as? Bool == true }.count == 1)
        }
    }

    @Test
    func terminalPausedCutAndOrdinaryStatesDoNotClaimActiveNativeProgress() throws {
        let active = liveRow()
        var finished = active
        finished.isFinished = true
        // Even an inconsistent stale isStreaming flag does not publish the status.
        var stopped = active
        stopped.isFinished = true
        stopped.setStreaming(false)
        var paused = active
        paused.setStreaming(false)
        paused.toolProgress = active.toolProgress // Stale display card on a paused turn.
        let ordinary = Message(role: .assistant, content: ordinaryText, isStreaming: true)
        for (template, existingState) in [(finished, "streaming"), (stopped, "finished"),
                                          (paused, "streaming"), (liveRow(cut: true), "streaming"),
                                          (ordinary, "streaming")] {
            var withText = template
            withText.content = ordinaryText
            for variant in jsonVariants {
                let exported = try rows(variant, [withText])
                #expect(exported.first?["state"] as? String == existingState)
                #expect(exported.first?[marker] == nil)
            }
        }
    }

    @Test
    func fencedPartialRemainsTextOnly() throws {
        let openFence = "```tool\n" + #"{"name":"list_dir","args":{"path":"INERT_FENCE"#
        var message = Message(role: .assistant, content: openFence, isStreaming: true)
        var progress = StreamingToolProgress()
        _ = progress.update(text: openFence, now: time)
        message.toolProgress = progress
        #expect(progress.cards.first?.origin == .textFence)
        for variant in jsonVariants {
            let exported = try rows(variant, [message])
            #expect(exported.first?["partialToolCall"] as? String == openFence)
            #expect(exported.first?[marker] == nil)
        }
    }

    @Test
    func markdownAndHTMLDoNotIncludeNativeProgress() throws {
        let visible = Message(role: .user, content: ordinaryText, isFinished: true)
        for variant in [ChatExportVariant.copyPlain, .saveMarkdown, .saveHTML] {
            let before = try #require(raw(variant, [visible]))
            #expect(raw(variant, [visible, liveRow()]) == before)
            #expect(raw(variant, [liveRow()]) == nil)
        }
    }
}
