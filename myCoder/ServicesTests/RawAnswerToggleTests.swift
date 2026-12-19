import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// User directive 2026-11-03 (п.3): the raw answer must be reachable by a
/// button next to resend/retry that swaps the rendered message for the raw
/// one. The old leaf-icon button (which turned the message into plain text for
/// selection) is no longer wanted.
@MainActor
@Suite("Кнопка сырого ответа у сообщения")
struct RawAnswerToggleTests {

    @Test("Сырой ответ берётся из событий провода, а не из разметки")
    func rawUsesWireEvents() {
        let raw = TurnPresentation.rawText(events: ["{\"delta\":1}", "[DONE]"], fallback: "rendered")
        #expect(raw == "{\"delta\":1}\n\n[DONE]")
    }

    @Test("Кнопка маскирует JSON внутри строки события и резервный текст")
    func rawDisplayMasksNestedWireEventsAndFallback() throws {
        let secret = "SYNTHETIC-81/TURN\"\\\n雪-fixture"
        SecretRedactor.register(secret)
        let ordinary = "обычный Unicode 見本"
        let inner = try JSONSerialization.data(withJSONObject: ["sample": secret, "label": ordinary])
        let outer = try JSONSerialization.data(withJSONObject: [
            "choices": [["delta": ["content": "ordinary reply"]]],
            "delta": String(decoding: inner, as: UTF8.self)
        ])
        let wire = String(decoding: outer, as: UTF8.self)
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest("data: " + wire)
        _ = accumulator.ingest("data: [DONE]")
        #expect(accumulator.content == "ordinary reply")
        let eventsUnchanged = accumulator.rawEvents == [wire, "[DONE]"]
        #expect(eventsUnchanged)

        let rendered = TurnPresentation.rawText(events: accumulator.rawEvents, fallback: "not used")
        #expect(rendered.hasSuffix("\n\n[DONE]"))
        let event = rendered.dropLast("\n\n[DONE]".count)
        let decoded = try #require(JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any])
        let encodedDelta = try #require(decoded["delta"] as? String)
        let delta = try #require(JSONSerialization.jsonObject(with: Data(encodedDelta.utf8)) as? [String: String])
        #expect(delta["sample"] == SecretRedactor.mask(secret))
        #expect(delta["label"] == ordinary)
        #expect(TurnPresentation.rawText(events: nil, fallback: secret) == SecretRedactor.mask(secret))
    }

    @Test("Без событий провода показывается текст сообщения")
    func fallsBackToMessageText() {
        #expect(TurnPresentation.rawText(events: nil, fallback: "answer") == "answer")
        #expect(TurnPresentation.rawText(events: [], fallback: "answer") == "answer")
    }

    @Test("Кнопка есть у любого непустого сообщения")
    func toggleAvailableForAnyNonEmptyMessage() {
        #expect(RawAnswerToggleLogic.canToggle(messageText: "ответ", rawEvents: nil))
        #expect(RawAnswerToggleLogic.canToggle(messageText: "", rawEvents: ["x"]))
        #expect(!RawAnswerToggleLogic.canToggle(messageText: "", rawEvents: nil))
    }

    @Test("Иконка и подсказка отражают текущий режим")
    func iconReflectsMode() {
        #expect(RawAnswerToggleLogic.icon(isRaw: false) == "chevron.left.forwardslash.chevron.right")
        #expect(RawAnswerToggleLogic.icon(isRaw: true) == "text.alignleft")
        #expect(RawAnswerToggleLogic.tooltipKey(isRaw: false) == .locRawText)
        #expect(RawAnswerToggleLogic.tooltipKey(isRaw: true) == .locFormatted)
    }

    @Test("Переключение меняет режим и не зависит от выделения текста")
    func toggleFlipsMode() {
        #expect(RawAnswerToggleLogic.toggled(isRaw: false) == true)
        #expect(RawAnswerToggleLogic.toggled(isRaw: true) == false)
    }
}
