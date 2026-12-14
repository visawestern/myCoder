import Foundation

/// Приводит аргументы вызова инструмента к нормальному JSON для показа.
///
/// Зачем: старые сохранённые сообщения содержат аргументы, сериализованные
/// через `NSArray`/`NSDictionary.description` (OpenStep):
/// `todos=( { content = "\U041e…"; id = plan; } )`. Такой текст не является
/// JSON, поэтому UI показывал его как есть — с `\U`-эскейпами и plist-синтаксисом.
/// Нормализатор декодирует эскейпы и, если это легаси-пара `key=(…)`/`key={…}`,
/// разбирает OpenStep-значение и возвращает красивый JSON.
package enum ToolArgumentNormalizer {

    /// Вход: строка аргументов (JSON, легаси `key=(…)`, обычный текст).
    /// Выход: pretty JSON, если строку удалось распознать, иначе nil.
    /// Зависимости: `UnicodeEscapeDecoder`, Foundation.
    package static func normalizedJSON(_ arguments: String) -> String? {
        // Валидный JSON парсим как есть: строковые значения могут содержать
        // литеральные `\U`, которые декодируем уже внутри значений, не ломая
        // JSON-синтаксис.
        if let object = jsonObject(arguments) {
            return prettyJSON(decodingStrings(in: object))
        }

        let decoded = UnicodeEscapeDecoder.decode(arguments)
        if let object = jsonObject(decoded) {
            return prettyJSON(decodingStrings(in: object))
        }

        if let object = legacyOpenStepObject(decoded) {
            return prettyJSON(decodingStrings(in: object))
        }

        return nil
    }

    /// Рекурсивно декодирует `\U`-эскейпы в строковых значениях JSON-дерева.
    package static func decodingStrings(in value: Any) -> Any {
        if let string = value as? String {
            return UnicodeEscapeDecoder.decode(string)
        }
        if let array = value as? [Any] {
            return array.map(decodingStrings(in:))
        }
        if let dictionary = value as? [String: Any] {
            return dictionary.mapValues(decodingStrings(in:))
        }
        return value
    }

    /// JSON-объект из строки (включая top-level массивы), иначе nil.
    package static func jsonObject(_ text: String) -> Any? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// Pretty JSON с отсортированными ключами; не-ASCII остаётся UTF-8.
    package static func prettyJSON(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys]
              ) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Легаси-формат `key=(…)` / `key={…}`: имя ключа + OpenStep-значение.
    /// Возвращает `[key: value]`, чтобы результат оставался JSON-объектом
    /// (его ждут `argumentSections` и `SessionPlanParser`).
    private static func legacyOpenStepObject(_ text: String) -> Any? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let equals = trimmed.firstIndex(of: "=") else { return nil }

        let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty,
              !key.contains(where: \.isWhitespace) else { return nil }

        let value = String(trimmed[trimmed.index(after: equals)...])
        // Новый формат `todos=[…]` (после фикса `jsonScalarString`) — тоже
        // приводим к объекту `{"todos": […]}`.
        if let json = jsonObject(value) {
            return [key: json]
        }
        guard let plist = openStepObject(value) else { return nil }
        return [key: plist]
    }

    /// Разбирает OpenStep-значение (`( … )` или `{ … }`) через Foundation.
    /// Вход: фрагмент plist-текста. Выход: Foundation-объект или nil.
    package static func openStepObject(_ text: String) -> Any? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = value.last, last == "," || last == ";" || last.isWhitespace {
            value.removeLast()
        }
        guard value.hasPrefix("(") || value.hasPrefix("{"),
              let data = value.data(using: .utf8) else { return nil }
        var format = PropertyListSerialization.PropertyListFormat.openStep
        return try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: &format
        )
    }
}
