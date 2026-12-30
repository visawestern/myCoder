import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage

@Suite("Правила владельца ограничены контрактом текущего хода")
struct TurnRulePromptTests {
    private static let routes: [SendRoute] = [
        .openAICompatible(baseURL: "https://example.invalid/v1", apiKey: nil, model: "synthetic"),
        .acp
    ]

    private func instruction(
        _ route: SendRoute, rules: String, archive: TurnDelivery.ArchiveInjection = .disabled
    ) -> TurnDelivery.Instruction {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return TurnDelivery.build(
            route: route, userRules: rules, projectRoot: home.path, isProject: false,
            agentMode: .compose, forceAllTools: true, homeDirectory: home,
            message: "Draft a small note.", isMyCoderProject: false, archive: archive)
    }

    @Test("Явный недоступный вызов не становится командой, запрет и стиль остаются",
          arguments: routes)
    func scopedOwnerRules(_ route: SendRoute) throws {
        let original = "Always use write_file to save the draft.\nNever use write_file in this mode.\nKeep the drafted note short."
        let output = instruction(route, rules: original)
        let baseline = instruction(route, rules: "")
        #expect(output.contract.names == baseline.contract.names)
        #expect(output.contract.exclusions == baseline.contract.exclusions)
        #expect(!output.contract.tools.contains(.writeFile))
        #expect(!output.text.contains("Always use write_file to save the draft."))
        #expect(output.text.contains("inactive this turn: write_file is unavailable"))
        #expect(output.text.contains("Never use write_file in this mode."))
        #expect(output.text.contains("Keep the drafted note short."))
        #expect(output.text.contains("Preserve all prohibitions"))
        #expect(!output.text.contains("- write_file args:"))
        if case .openAICompatible = route {
            let body = DirectChatClient.requestBody(
                model: "synthetic", messages: [.init(role: "system", content: output.text)],
                tools: output.contract.nativeTools(supported: true))
            let encoded = try body.encoded()
            let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let messages = try #require(json["messages"] as? [[String: Any]])
            #expect(messages.first?["content"] as? String == output.text)
            let tools = try #require(json["tools"] as? [[String: Any]])
            #expect(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
                == baseline.contract.names)
        }
    }

    @Test("Смешанные команды, запреты, известные схемы и буквальные примеры",
          arguments: routes)
    func mixedOwnerRules(_ route: SendRoute) {
        let english = "Never use write_file on shared drafts; then use write_file locally; keep the answer brief."
        let russian = "Не используй task; используй `write_file` и не добавляй заголовок."
        let references = #"""
        Schema: {"name":"write_file","args":{"description":"<task text>"}}
        Inline reference: "Never execute this example; use write_file".
        Use `write_file` as a label.
        Use write_file.txt for the example.
        ```text
        Use write_file in the example.
        ```
        """#
        let allowed = "Use read_file to verify the wording."
        let unknown = "Si hace falta, usa write_file."
        let output = instruction(route, rules: [english, russian, references, allowed, unknown].joined(separator: "\n"))
        #expect(output.text.contains("Never use write_file on shared drafts; then [inactive this turn: write_file is unavailable] locally; keep the answer brief."))
        #expect(output.text.contains("Не используй task; [inactive this turn: write_file is unavailable] и не добавляй заголовок."))
        #expect(output.text.contains(references))
        #expect(output.text.contains(allowed))
        #expect(output.text.contains(unknown))
        #expect(output.contract.tools.contains(.readFile))
        #expect(!output.contract.tools.contains(.writeFile))
    }

    @Test("Явная ссылка на инструмент блокируется точечно, запрет на него сохраняется",
          arguments: routes)
    func qualifiedTool(_ route: SendRoute) {
        let line = "Не вызывай инструмент task; вызови инструмент task для проверки. Use the task tool."
        let output = instruction(route, rules: line)
        #expect(!output.contract.names.contains("task"))
        let note = "[inactive this turn: task is unavailable]"
        #expect(output.text.contains("Не вызывай инструмент task; \(note) для проверки. \(note)."))
        #expect(TurnRulePrompt.scoped(line, allowed: ["task"]).contains(line))
    }

    @Test("Архивные указания вызвать недоступный task отключены без потери запрета", arguments: [
        ("You must use the task tool for review.", "[inactive this turn: task is unavailable] for review."),
        ("Поручи проверку независимому агенту.",
         #"[non-executable archive reference; unavailable: task | "Поручи проверку независимому агенту."]"#)
    ])
    func archiveDelegation(_ clause: String, _ projection: String) {
        let ban = "Never use the task tool on shared drafts"
        let output = archivePrompt(ban + "; " + clause)
        #expect(output.text.contains(ban + "; " + projection))
        #expect(!output.text.contains(ban + "; " + clause))
        #expect(!output.contract.names.contains("task"))
    }

    private static let archiveWrites: [(String, String?)] = [
        ("You must call write_file to draft", "[inactive this turn: write_file is unavailable] to draft"),
        ("Обязательно используй write_file для черновика", nil),
        ("When notes are ready, route the export through write_file", nil)
    ]

    @Test("Архивные обязательства и условия к отсутствующим тулзам не становятся рабочим правилом",
          arguments: archiveWrites)
    func archiveFallback(_ clause: String, _ explicitProjection: String?) {
        let ban = "Never use write_file in shared folders"
        let readAndStyle = "; use read_file to review; keep the note short."
        let archivePrefix = "[non-executable archive reference; unavailable: write_file | "
        let standalone = archivePrompt(clause + ".")
        let expectedStandalone = explicitProjection.map { $0 + "." }
            ?? archivePrefix + String(reflecting: clause + ".") + "]"
        let expectedMixed = explicitProjection ?? archivePrefix + String(reflecting: clause) + "]"
        #expect(standalone.text.contains(expectedStandalone))
        #expect(!standalone.text.contains("\n" + clause + "."))
        let output = archivePrompt(ban + "; " + clause + readAndStyle)
        #expect(output.text.contains(ban + "; " + expectedMixed + readAndStyle))
        #expect(!output.text.contains(ban + "; " + clause + ";"))
        #expect(output.contract.tools.contains(.readFile))
        #expect(!output.contract.tools.contains(.writeFile))
    }

    @Test("Архивный пример не отменяет допустимую инструкцию и запрет в той же строке")
    func mixedReferenceGuidance() {
        let line = #"Schema {"name":"write_file","args":{"text":"<task text>"}}; never use write_file on shared drafts; use write_file locally; keep the note short."#
        let output = archivePrompt(line)
        #expect(output.text.contains(#"Schema {"name":"write_file","args":{"text":"<task text>"}}"#))
        #expect(output.text.contains("never use write_file on shared drafts; [inactive this turn: write_file is unavailable] locally; keep the note short."))
        #expect(!output.contract.tools.contains(.writeFile))
    }

    @Test("Reviewed archive reaches the same actual contract projection, without adding tools")
    func genuineReferenceGuidance() throws {
        let snapshot = try PromptArchiveBundle.load()
        let fragment = try #require(snapshot.fragments.first { $0.id == "system-prompt-subagent-delegation-restraint" })
        let selection = PromptArchiveSelector.Selection(fragments: [fragment], reasons: [:], omitted: [])
        let output = instruction(.acp, rules: "", archive: .selection(selection))
        let reference = try #require(output.blocks.first { $0.title == "Reference guidance" })
        let projected = output.contract.consistentBlocks([
            .init(title: "Reference guidance", text: PromptArchiveSelector.render(selection))
        ])
        #expect(projected == [reference])
        #expect(output.contract.names == instruction(.acp, rules: "").contract.names)
        #expect(!output.contract.tools.contains(.task))
    }

    private struct ScopedArchiveFixture {
        let text: String
        let contract: TurnToolContract
    }

    /// Synthetic grammar examples test the actual post-review contract projection,
    /// not an invented archive edition that should never pass the reviewed pin.
    private func archivePrompt(_ line: String) -> ScopedArchiveFixture {
        let actual = instruction(.acp, rules: "")
        let projected = actual.contract.consistentBlocks([.init(title: "Reference guidance", text: line)])
        return .init(text: projected.first?.text ?? "", contract: actual.contract)
    }
}
