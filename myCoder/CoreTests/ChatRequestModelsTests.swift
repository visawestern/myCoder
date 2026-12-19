import Foundation
import Testing
@testable import MyCoderCore

/// Типизированные части запроса (книга, п. 3.3): схема инструмента и части сообщения.
///
/// Входы: значения моделей. Выходы: JSON, который уходит провайдеру.
@Suite("Запрос к провайдеру — схемы инструментов и части сообщения")
struct ChatRequestModelsTests {

    @Test("Схема инструмента даёт запись {type: function, function: {...}}")
    func toolSchemaJSON() throws {
        let schema = ToolSchema(name: "read_file", description: "Read a file",
                                parameters: ["type": "object", "required": ["path"]])
        let text = String(decoding: try schema.json.encoded(), as: UTF8.self)
        #expect(text == #"{"function":{"description":"Read a file","name":"read_file","parameters":{"required":["path"],"type":"object"}},"type":"function"}"#)
    }

    @Test("Части сообщения: текст, картинка image_url и файл MiMo Serve")
    func contentPartJSON() {
        #expect(MessageContentPart.text("hi").json == ["type": "text", "text": "hi"])
        #expect(MessageContentPart.imageURL("data:image/png;base64,AA").json
                == ["type": "image_url", "image_url": ["url": "data:image/png;base64,AA"]])
        #expect(MessageContentPart.file(mime: "text/x-swift", url: "file:///a.swift", filename: "a.swift").json
                == ["type": "file", "mime": "text/x-swift", "url": "file:///a.swift", "filename": "a.swift"])
        #expect(MessageContentPart.file(mime: "image/png", url: "u", filename: nil).json["filename"] == nil)
    }

    @Test("Прямой OpenAI-совместимый путь получает текст и картинки, но не прочие файлы")
    func openAICompatibleParts() {
        #expect(MessageContentPart.text("t").openAICompatible == .text("t"))
        #expect(MessageContentPart.file(mime: "image/jpeg", url: "data:x", filename: nil).openAICompatible
                == .imageURL("data:x"))
        #expect(MessageContentPart.file(mime: "text/plain", url: "file:///a", filename: "a").openAICompatible == nil)
    }

    @Test("Параметры вызова: целые без дробной части, system отдельно")
    func parameterFragment() throws {
        let fragment = ModelCallParametersStore.requestFragment(
            ModelCallParameters(temperature: 0.5, maxTokens: 1024, systemPrompt: " be brief "))
        #expect(fragment["system"] == "be brief")
        let text = String(decoding: try JSONValue.object(fragment).encoded(), as: UTF8.self)
        #expect(text == #"{"max_tokens":1024,"system":"be brief","temperature":0.5}"#)
    }
}
