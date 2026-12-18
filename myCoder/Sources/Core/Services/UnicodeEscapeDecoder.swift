import Foundation

/// Декодирует литеральные `\UXXXX` / `\uXXXX` escape-последовательности в
/// реальные символы.
///
/// Зачем: значения, прошедшие через `NSArray`/`NSDictionary.description`
/// (OpenStep-нотация), печатают не-ASCII как `\U043a\U043e\U0439…`. Такие
/// строки попадали в UI (варианты вопроса, аргументы `todo_write`), и вместо
/// русского текста пользователь видел escape-последовательности.
///
/// Функция чистая: тот же вход → тот же выход, без состояния и I/O.
/// Поддерживает суррогатные пары (`\Ud83d\Ude00` → 😀).
package enum UnicodeEscapeDecoder {

    /// Вход: произвольный текст (может содержать `\UXXXX`).
    /// Выход: текст с декодированными escape-последовательностями.
    /// Зависимости: нет.
    /// - What: декодирует `\UXXXX`-escape-последовательности, остальной текст оставляет как есть.
    package static func decode(_ text: String) -> String {
        guard text.contains("\\") else { return text }
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0

        while index < scalars.count {
            guard scalars[index] == "\\",
                  let code = codeUnit(at: index, in: scalars) else {
                result.append(scalars[index])
                index += 1
                continue
            }

            // Суррогатная пара: high surrogate + следующий `\uXXXX` low.
            if (0xD800...0xDBFF).contains(code),
               let (low, nextIndex) = lowSurrogate(after: index + 6, in: scalars) {
                let combined = 0x10000
                    + (UInt32(code - 0xD800) << 10)
                    + UInt32(low - 0xDC00)
                if let scalar = UnicodeScalar(combined) {
                    result.append(scalar)
                    index = nextIndex
                    continue
                }
            }

            if let scalar = UnicodeScalar(UInt32(code)) {
                result.append(scalar)
                index += 6
                continue
            }

            result.append(scalars[index])
            index += 1
        }

        return String(result)
    }

    /// Кодовая единица после `\u`/`\U` ровно из 4 hex-цифр, иначе nil.
    /// - Input: `index` — Int, `scalars` — [Unicode.Scalar]
    /// - Output: UInt16?
    /// - What: Кодовая единица после `\u`/`\U` ровно из 4 hex-цифр, иначе nil.
    /// - Dependencies: `Unicode`, `Scalar`, `UInt16`
    private static func codeUnit(
        at index: Int,
        in scalars: [Unicode.Scalar]
    ) -> UInt16? {
        guard index + 5 < scalars.count else { return nil }
        let marker = scalars[index + 1]
        guard marker == "u" || marker == "U" else { return nil }
        let digits = scalars[(index + 2)...(index + 5)]
        var value: UInt16 = 0
        for digit in digits {
            guard let nibble = hexValue(digit) else { return nil }
            value = value << 4 | UInt16(nibble)
        }
        return value
    }

    /// Low surrogate, идущий сразу после high surrogate, и позиция за ним.
    /// - Input: `start` — Int, `scalars` — [Unicode.Scalar]
    /// - Output: (UInt16, Int)?
    /// - What: Low surrogate, идущий сразу после high surrogate, и позиция за ним.
    /// - Dependencies: `Unicode`, `Scalar`, `UInt16`
    private static func lowSurrogate(
        after start: Int,
        in scalars: [Unicode.Scalar]
    ) -> (UInt16, Int)? {
        guard start + 5 < scalars.count,
              let code = codeUnit(at: start, in: scalars),
              (0xDC00...0xDFFF).contains(code) else { return nil }
        return (code, start + 6)
    }

    /// - Input: `scalar` — символ.
    /// - Output: значение hex-цифры или nil.
    /// - What: распознаёт 0-9, A-F, a-f.
    /// - Dependencies: нет.
    private static func hexValue(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 48...57: return UInt8(scalar.value - 48)       // 0-9
        case 65...70: return UInt8(scalar.value - 55)       // A-F
        case 97...102: return UInt8(scalar.value - 87)      // a-f
        default: return nil
        }
    }
}
