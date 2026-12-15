import Testing
import Foundation
@testable import MyCoderCore

/// Живой прогон 2026-11-21: в композере селектор маршрутизации выводил
/// «Единая: <полный gguf-id>» рядом с селектором модели, показывающим то же
/// имя. Две копии длинной строки при `.fixedSize()` раздували окно шире
/// экрана. Ярлык стал чистым и коротким, полное имя уходит в `.help`.
@Suite("Model Routing Label")
struct ModelRoutingLabelLogicTests {

    @Test("Single mode keeps the Единая prefix and caps the model name")
    func singleCapsModel() {
        let label = ModelRoutingLabelLogic.single(model: "Huihui-Qwen3.8-27B-abliterated-Swift-1.5-GSQ-RCQ-IQ3_XXS-mtp.gguf")
        #expect(label.hasPrefix("Единая: "))
        #expect(label.count <= ModelRoutingLabelLogic.singlePrefix.count + ModelRoutingLabelLogic.maxModelLabelLength)
        #expect(!label.contains("IQ3_XXS-mtp.gguf"))
    }

    @Test("A short model name is shown in full")
    func shortModelUnchanged() {
        #expect(ModelRoutingLabelLogic.single(model: "gpt-4o-mini") == "Единая: gpt-4o-mini")
        #expect(ModelRoutingLabelLogic.single(model: "ab") == "Единая: ab")
    }

    @Test("An empty model name becomes the em placeholder")
    func emptyModel() {
        #expect(ModelRoutingLabelLogic.single(model: "") == "Единая: —")
    }

    @Test("Whitespace-only model is treated as empty")
    func whitespaceModel() {
        #expect(ModelRoutingLabelLogic.single(model: "   ") == "Единая: —")
    }

    @Test("Per-role label keeps the exact count contract")
    func perRoleCount() {
        #expect(ModelRoutingLabelLogic.perRole(count: 0) == "Маршруты: 0")
        #expect(ModelRoutingLabelLogic.perRole(count: 2) == "Маршруты: 2")
    }

    @Test("Middle truncation makes an ellipsis marker")
    func truncateMarker() {
        #expect(ModelRoutingLabelLogic.truncated("abcdefgh", limit: 5) == "abcd…")
        #expect(ModelRoutingLabelLogic.truncated("abc", limit: 5) == "abc")
    }

    @Test("Truncation on a tiny limit still terminates")
    func truncateTinyLimit() {
        #expect(ModelRoutingLabelLogic.truncated("abcdefgh", limit: 2) == "a…")
        #expect(ModelRoutingLabelLogic.truncated("abcdefgh", limit: 1) == "…")
    }

    @Test("A label at the exact limit is untouched")
    func exactLimit() {
        #expect(ModelRoutingLabelLogic.truncated("abcd", limit: 4) == "abcd")
    }
}