import Foundation

/// Только для отображения. Частично прочитанные значения не передаются исполнителю.
enum StreamingJSONFields {
    /// - Input: JSON-аргументы или текстовый блок с такими аргументами.
    /// - Output: пары строк, включая безопасный префикс последнего значения.
    /// - What: пропускает имя инструмента и вложенные кавычки внутри содержимого.
    /// - Dependencies: quotedString, Foundation.
    static func strings(in input: String) -> [String: String] {
        let source = Array(input.utf8)
        var fields: [String: String] = [:]
        var index = 0
        while index < source.count {
            guard source[index] == 34 else {
                index += 1
                continue
            }
            let key = quotedString(source, index: &index)
            while index < source.count, source[index] <= 32 { index += 1 }
            guard index < source.count, source[index] == 58 else { continue }
            index += 1
            while index < source.count, source[index] <= 32 { index += 1 }
            if index < source.count, source[index] == 34 {
                fields[key] = quotedString(source, index: &index)
            }
        }
        return fields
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
