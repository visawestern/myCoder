import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Session transcript export/share")
struct SessionTranscriptLogicTests {

    @Test func markdownHasHeaderAndTurns() {
        let messages = [
            Message(role: .user, content: "fix login", isFinished: true),
            Message(role: .assistant, content: "done", isFinished: true),
        ]
        let md = SessionTranscriptLogic.markdown(
            title: "Login bug",
            messages: messages,
            exportedAt: Date(timeIntervalSince1970: 0)
        )
        #expect(md.hasPrefix("# Login bug"))
        #expect(md.contains("## User"))
        #expect(md.contains("fix login"))
        #expect(md.contains("## Assistant"))
        #expect(md.contains("done"))
        #expect(md.contains("Exported from myCoder"))
    }

    @Test func toolCallsSurviveExport() {
        let message = Message(
            role: .assistant,
            content: "",
            toolCalls: nil,
            isStreaming: false,
            parts: [.toolCall(name: "read_file", args: "{\"path\":\"a.swift\"}", result: "let a = 1", callID: "c1")],
            isFinished: true
        )
        let body = SessionTranscriptLogic.bodyText(for: message)
        #expect(body.contains("tool: read_file"))
        #expect(body.contains("a.swift"))
        #expect(body.contains("let a = 1"))
    }

    @Test func emptySessionKeepsHeaderOnly() {
        let md = SessionTranscriptLogic.markdown(title: "Empty", messages: [])
        #expect(md.contains("# Empty"))
        #expect(!md.contains("## User"))
    }

    @Test func fileNameIsFilesystemSafe() {
        #expect(SessionTranscriptLogic.fileName(title: "fix/login: bug") == "fix-login- bug.md")
        #expect(SessionTranscriptLogic.fileName(title: "   " ) == "chat-transcript.md")
        #expect(SessionTranscriptLogic.fileName(title: String(repeating: "x", count: 200)).count <= 63)
    }
}

@MainActor
@Suite("Session transcript redaction")
struct SessionTranscriptRedactionTests {

    @Test(arguments: [false, true])
    func sidebarTranscriptMasksRecordedValues(escapeSlashes: Bool) throws {
        let fixture = "FIXTURE8-1/\"\\\n秘密-sentinel-8.1-x74n"
        let titleKey = "FIXTURE81_UNIQUE_TITLE_x74n"
        SecretRedactor.register(fixture)
        SecretRedactor.register(titleKey)
        let title = "Отчёт 中 \(titleKey)"
        let note = "Примечание 🧪: \(fixture)"
        let ordinary = "Строки: ё, 中, 🙂; обычные / \\ \" без изменений."
        let data = try JSONSerialization.data(
            withJSONObject: ["sample": fixture, "ordinary": ordinary],
            options: escapeSlashes ? [.sortedKeys] : [.sortedKeys, .withoutEscapingSlashes]
        )
        let args = String(decoding: data, as: UTF8.self)
        let original = Message(
            role: .assistant,
            content: ordinary + "\n" + fixture,
            toolCalls: nil,
            isStreaming: false,
            parts: [
                .toolCall(name: "read_file", args: args, result: fixture + "\n" + ordinary, callID: "fake-call"),
                .orchestratorNote(note)
            ],
            isFinished: true
        )

        let markdown = SessionTranscriptLogic.markdown(
            title: title,
            messages: [original],
            exportedAt: Date(timeIntervalSince1970: 0)
        )
        let containsFixture = markdown.contains("sentinel-8.1-x74n")
        let containsTitleKey = markdown.contains(titleKey)
        #expect(!containsFixture)
        #expect(!containsTitleKey)
        #expect(markdown.hasPrefix("# Отчёт 中 \(SecretRedactor.mask(titleKey))\n"))
        #expect(markdown.contains(ordinary + "\n" + SecretRedactor.mask(fixture)))
        #expect(markdown.contains("Примечание 🧪: " + SecretRedactor.mask(fixture)))
        #expect(markdown.contains("\n```\n" + SecretRedactor.mask(fixture) + "\n" + ordinary + "\n```"))

        let prefix = "`tool: read_file` "
        let argumentLine = try #require(markdown.split(separator: "\n").first { $0.hasPrefix(prefix) })
        let decoded = try #require(JSONSerialization.jsonObject(
            with: Data(argumentLine.dropFirst(prefix.count).utf8)
        ) as? [String: String])
        let maskedSample = decoded["sample"] == SecretRedactor.mask(fixture)
        #expect(maskedSample)
        #expect(decoded["ordinary"] == ordinary)

        let name = SessionTranscriptLogic.fileName(title: title)
        let nameContainsTitleKey = name.contains(titleKey)
        #expect(!nameContainsTitleKey)
        #expect(name.hasPrefix("Отчёт 中 "))
        #expect(name.hasSuffix(".md"))
    }

    @Test("Sidebar transcript masks Unicode-escaped tool arguments and results")
    func sidebarTranscriptMasksNestedToolPayloads() throws {
        let fixture = "FIXTURE-SIDEBAR-雪-private-receipt"
        SecretRedactor.register(fixture)
        let inner = #"{"value":"FIXTURE-SIDEBAR-\u96ea-private-receipt","display":"保留 / 👍","access\u005ftoken":"short\u0040value"}"#
        let data = try JSONSerialization.data(withJSONObject: ["envelope": inner], options: [.sortedKeys])
        let payload = String(decoding: data, as: UTF8.self)
        let message = Message(role: .assistant, content: "Соседняя строка", parts: [
            .toolCall(name: "fixture", args: payload, result: payload, callID: "synthetic")
        ], isFinished: true)

        let transcript = SessionTranscriptLogic.markdown(title: "Fixture", messages: [message])
        let prefix = "`tool: fixture` "
        let argumentLine = try #require(transcript.split(separator: "\n").first { $0.hasPrefix(prefix) })
        let result = try #require(transcript.components(separatedBy: "\n```\n").dropFirst().first)
        for field in [String(argumentLine.dropFirst(prefix.count)), result] {
            let wrapper = try #require(JSONSerialization.jsonObject(with: Data(field.utf8)) as? [String: String])
            let nested = try #require(wrapper["envelope"])
            let decoded = try #require(JSONSerialization.jsonObject(with: Data(nested.utf8)) as? [String: String])
            #expect(decoded["value"] == SecretRedactor.mask(fixture))
            #expect(decoded["access_token"] == "…[masked]")
            #expect(decoded["display"] == "保留 / 👍")
        }
        #expect(!transcript.contains("private-receipt"))
        #expect(transcript.contains("Соседняя строка"))
        guard case let .toolCall(_, originalArgs, originalResult, _) = try #require(message.parts.first) else {
            Issue.record("The original tool call must remain intact")
            return
        }
        #expect(originalArgs == payload)
        #expect(originalResult == payload)
    }
}
