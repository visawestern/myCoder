import Foundation

/// Значение JSON без потерь (книга, п. 3.3).
///
/// Граница между байтами провайдера и типизированными моделями: тело
/// разбирается в `JSONValue`, а уже из него строятся модели ответа. Поле,
/// которое модель не знает, остаётся значением и не ломает разбор. Числа
/// хранятся как `Double`: целые до 2^53 передаются без потерь, а идентификаторы
/// провайдеры присылают строками.
package enum JSONValue: Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

// MARK: - Codable

extension JSONValue: Codable {
    /// - Input: декодер с одним значением JSON.
    /// - Output: значение любого вида JSON.
    /// - What: пробует null, логическое, число, строку, массив и объект по очереди;
    ///   логическое идёт раньше числа, иначе `true` стал бы единицей.
    /// - Dependencies: `matching(_:in:)`.
    package init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = Self.matching(Bool.self, in: container) {
            self = .bool(value)
        } else if let value = Self.matching(Double.self, in: container) {
            self = .number(value)
        } else if let value = Self.matching(String.self, in: container) {
            self = .string(value)
        } else if let value = Self.matching([JSONValue].self, in: container) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    /// - Input: кодировщик.
    /// - Output: нет; пишет значение.
    /// - What: целое число пишется без дробной части (`1024`, не `1024.0`).
    /// - Dependencies: `integerValue`.
    package func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            if let integer = Self.integerValue(value) {
                try container.encode(integer)
            } else {
                try container.encode(value)
            }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// - Input: тип и контейнер одного значения.
    /// - Output: значение этого типа или nil, если JSON другого вида.
    /// - What: несовпадение вида — не ошибка разбора, а повод пробовать дальше.
    /// - Dependencies: нет.
    private static func matching<T: Decodable>(_ type: T.Type,
                                               in container: SingleValueDecodingContainer) -> T? {
        do {
            return try container.decode(type)
        } catch {
            return nil
        }
    }

    /// - Input: число.
    /// - Output: Int64 для целого в безопасном диапазоне, иначе nil.
    /// - What: отличает 3 от 3.5 для записи без `.0`.
    /// - Dependencies: нет.
    private static func integerValue(_ value: Double) -> Int64? {
        guard value.isFinite, value.rounded() == value, abs(value) < 9_007_199_254_740_992 else { return nil }
        return Int64(value)
    }
}

// MARK: - Bytes

extension JSONValue {
    /// - Input: байты JSON.
    /// - Output: разобранное значение.
    /// - What: единственная точка входа байтов в типизированный разбор.
    /// - Dependencies: `JSONDecoder`.
    package static func decode(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// - Input: байты, которые могут и не быть JSON.
    /// - Output: значение или nil, если это не JSON.
    /// - What: для проб и необязательных ответов, где не-JSON — обычный
    ///   исход, а не ошибка; ответ модели разбирайте через `decode`.
    /// - Dependencies: `decode`.
    package static func parsedIfJSON(_ data: Data) -> JSONValue? {
        do {
            return try decode(data)
        } catch {
            return nil
        }
    }

    /// - Input: нет.
    /// - Output: байты JSON с отсортированными ключами.
    /// - What: устойчивый порядок ключей для запросов и тестов.
    /// - Dependencies: `JSONEncoder`.
    package func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// Компактный текст JSON (аргументы-объекты, сырой ответ); "null" при сбое.
    package var jsonText: String {
        do {
            return String(decoding: try encoded(), as: UTF8.self)
        } catch {
            return "null"
        }
    }
}

// MARK: - Property list

extension JSONValue {
    /// - Input: значение property list (`PropertyListSerialization`).
    /// - Output: то же значение как JSON или nil для данных и дат.
    /// - What: граница со старым форматом OpenStep, в котором модели иногда
    ///   присылают аргументы (`{a = b;}`, `("x", "y")`): строки, числа,
    ///   массивы и словари.
    /// - Dependencies: нет.
    package init?(propertyList value: Any) {
        switch value {
        case let text as String:
            self = .string(text)
        case let number as NSNumber:
            self = .number(number.doubleValue)
        case let array as [Any]:
            let items = array.compactMap(JSONValue.init(propertyList:))
            guard items.count == array.count else { return nil }
            self = .array(items)
        case let dictionary as [String: Any]:
            var object: [String: JSONValue] = [:]
            for (key, item) in dictionary {
                guard let converted = JSONValue(propertyList: item) else { return nil }
                object[key] = converted
            }
            self = .object(object)
        default:
            return nil
        }
    }

    /// Текст JSON с отступами (вывод инструмента для чтения человеком).
    package var prettyJSONText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        do {
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        } catch {
            return jsonText
        }
    }
}

// MARK: - Access

extension JSONValue {
    /// Поле объекта; nil для отсутствующего поля и для не-объекта.
    package subscript(key: String) -> JSONValue? {
        guard case .object(let object) = self else { return nil }
        return object[key]
    }

    /// Словарь объекта или nil.
    package var objectValue: [String: JSONValue]? {
        guard case .object(let object) = self else { return nil }
        return object
    }

    /// Элементы массива или nil.
    package var arrayValue: [JSONValue]? {
        guard case .array(let array) = self else { return nil }
        return array
    }

    /// Строка или nil (число строкой не считается).
    package var stringValue: String? {
        guard case .string(let text) = self else { return nil }
        return text
    }

    /// Логическое значение или nil.
    package var boolValue: Bool? {
        guard case .bool(let flag) = self else { return nil }
        return flag
    }

    /// Целое: число или строка с целым (шлюзы шлют токены строкой).
    package var intValue: Int? {
        switch self {
        case .number(let value):
            guard value.isFinite, abs(value) < Double(Int.max) else { return nil }
            return Int(value)
        case .string(let text):
            return Int(text)
        default:
            return nil
        }
    }

    /// Дробное: число или строка с числом.
    package var doubleValue: Double? {
        switch self {
        case .number(let value): return value
        case .string(let text): return Double(text)
        default: return nil
        }
    }

    /// Значение аргумента инструмента строкой: строка как есть, число и
    /// логическое — текстом, объект и массив — компактным JSON, null — nil.
    package var argumentText: String? {
        switch self {
        case .null: return nil
        case .string(let text): return text
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let value):
            if let integer = Self.integerValue(value) { return String(integer) }
            return String(value)
        case .array, .object: return jsonText
        }
    }

    /// - Input: ключ и значение.
    /// - Output: тот же объект с заменённым полем; не-объект не меняется.
    /// - What: правка поля тела запроса без распаковки словаря.
    /// - Dependencies: нет.
    package func setting(_ key: String, to value: JSONValue) -> JSONValue {
        guard case .object(var object) = self else { return self }
        object[key] = value
        return .object(object)
    }

    /// - Input: объект.
    /// - Output: поля, которых нет среди известных.
    /// - What: сохраняет незнакомое для отладки вместо потери.
    /// - Dependencies: нет.
    package static func unknownFields(of object: [String: JSONValue], known: Set<String>) -> [String: JSONValue] {
        object.filter { !known.contains($0.key) }
    }
}

// MARK: - Literals

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByStringInterpolation, ExpressibleByIntegerLiteral,
                     ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral,
                     ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    package init(stringLiteral value: String) { self = .string(value) }
    package init(integerLiteral value: Int) { self = .number(Double(value)) }
    package init(floatLiteral value: Double) { self = .number(value) }
    package init(booleanLiteral value: Bool) { self = .bool(value) }
    package init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    package init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}
