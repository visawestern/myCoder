import Testing
import Foundation
@testable import MyCoderCore

/// Живой прогон 2026-11-21: в композере селектор маршрутизации выводил
/// «Единая: <полный gguf-id>» рядом с селектором модели, показывающим то же
/// имя. Две копии длинной строки при `.fixedSize()` раздували окно шире
/// экрана. Ярлык стал чистым и коротким, полное имя уходит в `.help`.
@Suite("Model Routing Label")
struct ModelRoutingLabelLogicTests {

    @Test("English controls never use a Russian prefix in the title, tooltip or role count")
    func englishRoutingLabels() {
        #expect(LocalizationRuntime.t("Single", language: .english) == "Single")
        #expect(ModelRoutingLabelLogic.single(model: "mock-a", language: .english) == "Single: mock-a")
        #expect(ModelRoutingLabelLogic.perRole(ready: 5, total: 6, language: .english) == "Routes: 5/6")
        #expect(ModelRoutingLabelLogic.perRole(ready: 0, total: 0, language: .english) == "Routes: 0")
        #expect(LocalizationRuntime.t("Single", language: .russian) == "Единая")
    }

    @Test("Route formats preserve model names and counts in every supported language")
    func routingFormats() {
        for language in AppLanguage.allCases {
            let label = ModelRoutingLabelLogic.single(model: "demo-42", language: language)
            let roles = ModelRoutingLabelLogic.perRole(ready: 2, total: 3, language: language)
            #expect(label.contains("demo-42"))
            #expect(roles.contains("2/3"))
            #expect(!roles.contains("%@") && !label.contains("%@"))
        }
    }

    @Test("Single mode keeps the Единая prefix and caps the model name")
    func singleCapsModel() {
        let label = ModelRoutingLabelLogic.single(model: "Huihui-Qwen3.8-27B-abliterated-Swift-1.5-GSQ-RCQ-IQ3_XXS-mtp.gguf", language: .russian)
        #expect(label.hasPrefix("Единая: "))
        #expect(label.count <= "Единая: ".count + ModelRoutingLabelLogic.maxModelLabelLength)
        #expect(!label.contains("IQ3_XXS-mtp.gguf"))
    }

    @Test("A short model name is shown in full")
    func shortModelUnchanged() {
        #expect(ModelRoutingLabelLogic.single(model: "gpt-4o-mini", language: .russian) == "Единая: gpt-4o-mini")
        #expect(ModelRoutingLabelLogic.single(model: "ab", language: .russian) == "Единая: ab")
    }

    @Test("An empty model name becomes the em placeholder")
    func emptyModel() {
        #expect(ModelRoutingLabelLogic.single(model: "", language: .russian) == "Единая: —")
    }

    @Test("Whitespace-only model is treated as empty")
    func whitespaceModel() {
        #expect(ModelRoutingLabelLogic.single(model: "   ", language: .russian) == "Единая: —")
    }

    @Test("Per-role label keeps the exact count contract")
    func perRoleCount() {
        #expect(ModelRoutingLabelLogic.perRole(ready: 0, total: 0, language: .russian) == "Маршруты: 0")
        #expect(ModelRoutingLabelLogic.perRole(ready: 2, total: 0, language: .russian) == "Маршруты: 2")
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