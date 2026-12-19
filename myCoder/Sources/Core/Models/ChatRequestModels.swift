import Foundation

/// Описание инструмента для поля `tools` OpenAI-совместимого запроса
/// (книга, п. 3.3): имя, описание и JSON Schema параметров.
package struct ToolSchema: Equatable, Sendable {
    package var name: String
    package var description: String
    /// JSON Schema объекта параметров.
    package var parameters: JSONValue

    /// - Input: имя, описание и схема параметров.
    /// - Output: описание инструмента.
    /// - What: хранит то, что модель увидит в `tools`.
    /// - Dependencies: `JSONValue`.
    package init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }

    /// Запись `{type: "function", function: {name, description, parameters}}`.
    package var json: JSONValue {
        [
            "type": "function",
            "function": [
                "name": .string(name),
                "description": .string(description),
                "parameters": parameters,
            ],
        ]
    }
}

/// Часть сообщения пользователя: текст, картинка или файл (книга, п. 3.3).
///
/// Прямой OpenAI-совместимый путь получает картинку как `image_url`, сервер
/// MiMo Serve — как часть `file` с MIME и data-URL.
package enum MessageContentPart: Equatable, Sendable {
    case text(String)
    /// OpenAI `image_url` с data-URL или адресом.
    case imageURL(String)
    /// Файл: MIME, адрес (data-URL или `file://`) и необязательное имя.
    case file(mime: String, url: String, filename: String?)

    /// JSON части в форме, которую ждёт провайдер.
    package var json: JSONValue {
        switch self {
        case .text(let text):
            return ["type": "text", "text": .string(text)]
        case .imageURL(let url):
            return ["type": "image_url", "image_url": ["url": .string(url)]]
        case .file(let mime, let url, let filename):
            var object: [String: JSONValue] = ["type": "file", "mime": .string(mime), "url": .string(url)]
            if let filename { object["filename"] = .string(filename) }
            return .object(object)
        }
    }

    /// Часть для прямого OpenAI-совместимого пути: текст как есть, картинка —
    /// `image_url`; файл не-картинка такому пути не передаётся (nil).
    package var openAICompatible: MessageContentPart? {
        switch self {
        case .text, .imageURL:
            return self
        case .file(let mime, let url, _):
            return MessagePartsBuilder.isImageMimeType(mime) ? .imageURL(url) : nil
        }
    }

    /// Текст части, если это текст.
    package var text: String? {
        guard case .text(let text) = self else { return nil }
        return text
    }
}
