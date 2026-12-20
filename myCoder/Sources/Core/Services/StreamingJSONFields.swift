import Foundation

/// Только для отображения. Частично прочитанные значения не передаются исполнителю.
enum StreamingJSONFields {
    private enum Value {
        case string(String)
        case object(Range<Int>, complete: Bool)
        case other

        var string: String? {
            if case let .string(value) = self { return value }
            return nil
        }
    }

    /// The already selected display scope; it is never passed to execution.
    enum ArgumentScope {
        case object([UInt8], Range<Int>, complete: Bool)
        case encoded(String)
        case unavailable

        var byteCount: Int {
            switch self {
            case let .object(source, range, complete):
                let slice = source[range]
                // This is a progress estimate, not an execution parse. Limit
                // secondary validation so a complete large argument is never
                // deserialized again for every following streamed fragment.
                guard complete, slice.count <= 16 * 1024 else { return slice.count }
                do {
                    guard try JSONSerialization.jsonObject(with: Data(slice)) is [String: Any]
                    else { return 0 }
                } catch {
                    return 0
                }
                return slice.count
            case let .encoded(json):
                return StreamingJSONFields.argumentByteCount(in: json)
            case .unavailable:
                return 0
            }
        }
    }

    /// - Input: shorthand or decoded JSON argument text.
    /// - Output: byte count of its root argument object, if available.
    /// - What: counts only the selected prefix; rejects malformed small, complete objects.
    /// - Dependencies: `skipContainer`, `ArgumentScope.byteCount`.
    static func argumentByteCount(in input: String) -> Int {
        let source = Array(input.utf8)
        guard let start = source.firstIndex(where: { $0 > 32 }), source[start] == 123 else { return 0 }
        var end = start
        let complete = skipContainer(source, index: &end)
        guard !complete || !source[end...].contains(where: { $0 > 32 }) else { return 0 }
        return ArgumentScope.object(source, start..<end, complete: complete).byteCount
    }

    /// - Input: частичный JSON аргументов нативного/сокращённого вызова.
    /// - Output: строки только из корневого объекта.
    /// - What: чужие одноимённые поля в метаданных не подменяют аргументы.
    /// - Dependencies: members.
    static func strings(in input: String) -> [String: String] {
        let source = Array(input.utf8)
        let start = source.firstIndex(where: { $0 > 32 }) ?? source.endIndex
        return members(source, at: start).compactMapValues(\.string)
    }

    /// - Input: частичный JSON текстового вызова, иногда с префиксом перед объектом.
    /// - Output: имя, строки и границы выбранного объекта аргументов.
    /// - What: применяет ту же вложенность и приоритет args/arguments/parameters,
    ///   что decodeSingleCall; принимает объект и JSON, переданный строкой.
    /// - Dependencies: members, strings(in:).
    static func call(in input: String) -> (name: String, arguments: [String: String], scope: ArgumentScope)? {
        let source = Array(input.utf8)
        guard let start = source.firstIndex(of: 123) else { return nil }
        var envelope = members(source, at: start)
        if envelope["name"] == nil, case let .object(range, _)? = envelope["function"] {
            envelope = members(source, at: range.lowerBound)
        }
        guard let name = envelope["name"]?.string else { return nil }
        switch envelope["args"] ?? envelope["arguments"] ?? envelope["parameters"] {
        case let .object(range, complete)?:
            return (name, members(source, at: range.lowerBound).compactMapValues(\.string),
                    .object(source, range, complete: complete))
        case let .string(json)?:
            return (name, strings(in: json), .encoded(json))
        default:
            return (name, [:], .unavailable)
        }
    }

    /// - Input: байты частичного JSON и индекс открывающей фигурной скобки.
    /// - Output: члены одного объекта, включая безопасный префикс последней строки.
    /// - What: собирает поля данного уровня, не разбирая вложенные объекты и массивы как поля.
    /// - Dependencies: quotedString, readValue, skipSpace.
    private static func members(_ source: [UInt8], at start: Int) -> [String: Value] {
        guard start < source.count, source[start] == 123 else { return [:] }
        var fields: [String: Value] = [:]
        var index = start + 1
        while index < source.count {
            skipSpace(source, index: &index)
            guard index < source.count, source[index] == 34 else { break }
            let key = quotedString(source, index: &index)
            skipSpace(source, index: &index)
            guard index < source.count, source[index] == 58 else { break }
            index += 1
            skipSpace(source, index: &index)
            guard index < source.count else { break }
            fields[key] = readValue(source, index: &index)
            skipSpace(source, index: &index)
            guard index < source.count, source[index] == 44 else { break }
            index += 1
        }
        return fields
    }

    /// - Input: байты и позиция первого байта значения.
    /// - Output: строка, позиция вложенного объекта или непросматриваемое значение.
    /// - What: следующий индекс остаётся на том же уровне объекта.
    /// - Dependencies: quotedString, skipContainer.
    private static func readValue(_ source: [UInt8], index: inout Int) -> Value {
        switch source[index] {
        case 34:
            return .string(quotedString(source, index: &index))
        case 123:
            let start = index
            let complete = skipContainer(source, index: &index)
            return .object(start..<index, complete: complete)
        case 91:
            _ = skipContainer(source, index: &index)
            return .other
        default:
            while index < source.count, ![44, 93, 125].contains(source[index]) { index += 1 }
            return .other
        }
    }

    /// - Input: байты и индекс открывающей скобки объекта или массива.
    /// - Output: найден ли конец контейнера; индекс стоит после него или в конце среза.
    /// - What: пропускает вложенные значения и не считает разделители внутри строк.
    /// - Dependencies: skipQuotedValue.
    private static func skipContainer(_ source: [UInt8], index: inout Int) -> Bool {
        var depth = 0
        while index < source.count {
            switch source[index] {
            case 34:
                skipQuotedValue(source, index: &index)
                continue
            case 91, 123: depth += 1
            case 93, 125: depth -= 1
            default: break
            }
            index += 1
            if depth == 0 { return true }
        }
        return false
    }

    /// - Input: байты и индекс открывающей кавычки.
    /// - Output: позиция после строки или в конце среза.
    /// - What: пропускает строку, которой не требуется декодирование.
    /// - Dependencies: нет.
    private static func skipQuotedValue(_ source: [UInt8], index: inout Int) {
        index += 1
        while index < source.count {
            let byte = source[index]
            index += 1
            if byte == 34 { return }
            if byte == 92, index < source.count { index += 1 }
        }
    }

    /// - Input: байты и текущий индекс.
    /// - Output: позиция первого непробельного байта.
    /// - What: пропускает пробельные разделители JSON.
    /// - Dependencies: нет.
    private static func skipSpace(_ source: [UInt8], index: inout Int) {
        while index < source.count, source[index] <= 32 { index += 1 }
    }

    /// - Input: байты одного среза и индекс открывающей кавычки.
    /// - Output: декодированный префикс строки и индекс следующего байта.
    /// - What: не показывает часть незаконченного экранирования или суррогатной пары.
    /// - Dependencies: JSONDecoder.
    private static func quotedString(_ source: [UInt8], index: inout Int) -> String {
        index += 1
        let start = index
        var escaped = false
        while index < source.count, source[index] != 34 {
            if source[index] == 92 {
                guard index + 1 < source.count else { break }
                var length = 2
                if source[index + 1] == 117 {
                    length = 6
                    guard index + length <= source.count else { break }
                    let digits = String(decoding: source[(index + 2)..<(index + length)], as: UTF8.self)
                    if let value = UInt16(digits, radix: 16), (0xD800...0xDBFF).contains(value) {
                        length += 6
                        guard index + length <= source.count else { break }
                    }
                }
                escaped = true
                index += length
            } else {
                index += 1
            }
        }
        let value = source[start..<index]
        index = index < source.count && source[index] == 34 ? index + 1 : source.count
        guard escaped else { return String(decoding: value, as: UTF8.self) }
        var quoted = Data([34])
        quoted.append(contentsOf: value)
        quoted.append(34)
        do {
            return try JSONDecoder().decode(String.self, from: quoted)
        } catch {
            // Нестандартный текстовый ответ с буквальным переводом строки.
            return String(decoding: value, as: UTF8.self)
        }
    }
}
