import Foundation

import MyCoderCore
import MyCoderStorage
/// Решает, есть ли в коде уже встроенная нумерация строк (`42 | код`).
///
/// Зачем: `ContextMaterializer` встраивает РЕАЛЬНЫЕ номера строк файла, чтобы
/// модель и пользователь видели точные строки для цитат. Кодовый блок в чате
/// (`CodeBlockSpoilerView`) исторически рисовал свой gutter `1, 2, 3…`, из-за
/// чего появлялись два столбца номеров (C4, скриншот владельца 2026-11-09).
///
/// Логика намеренно строгая: блок считается нумерованным, только если КАЖДАЯ
/// непустая строка начинается с `N | ` и номера идут подряд. Иначе обычный
/// код с оператором `|` или diff не будет ошибочно принят за нумерацию.
package enum CodeLineNumberingLogic {

    /// Встроенные номера строк, если они есть.
    ///
    /// Вход: `code` — содержимое кодового блока.
    /// Выход: массив номеров (по одной записи на непустую строку) или nil,
    /// если блок не является нумерованным.
    /// Зависимости: только Foundation (`NSRegularExpression`).
    /// - Input: `code` — String
    /// - Output: [Int]?
    /// - What: Встроенные номера строк, если они есть.
    /// - Dependencies: `NSRegularExpression`
    package static func embeddedLineNumbers(in code: String) -> [Int]? {
        let lines = code.components(separatedBy: "\n")
        guard let regex = try? NSRegularExpression(pattern: #"^\s*(\d+)\s*\|\s?"#) else {
            return nil
        }

        var numbers: [Int] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range),
                  let numberRange = Range(match.range(at: 1), in: line),
                  let number = Int(line[numberRange]) else {
                return nil
            }
            numbers.append(number)
        }

        // Одна строка — статистически неотличима от кода вида `1 | x`;
        // требуем минимум две строки и строгую последовательность +1.
        guard numbers.count >= 2 else { return nil }
        for index in 1..<numbers.count where numbers[index] != numbers[index - 1] + 1 {
            return nil
        }
        return numbers
    }

    /// Нужно ли рисовать собственный gutter кодового блока.
    ///
    /// Вход: `code` — содержимое блока; `showLineNumbers` — настройка
    /// «показывать номера строк».
    /// Выход: true, только если настройка включена и номера не встроены.
    /// Зависимости: `embeddedLineNumbers(in:)`.
    /// - Input: `code` — String, `showLineNumbers` — Bool
    /// - Output: Bool
    /// - What: Нужно ли рисовать собственный gutter кодового блока.
    /// - Dependencies: нет
    package static func shouldShowGutter(code: String, showLineNumbers: Bool) -> Bool {
        guard showLineNumbers else { return false }
        return embeddedLineNumbers(in: code) == nil
    }
}

/// Перенос длинных служебных блоков в чате (owner directive 2026-12-03).
///
/// Вызов инструмента и его результат приходят одной длинной строкой JSON.
/// Раньше такой блок шёл через gutter + горизонтальный ScrollView: номера
/// строк не совпадали с логическими строками, JSON уезжал за границу панели
/// и появлялся горизонтальный скроллбар. Для служебных языков перенос по
/// словам включается всегда и независимо от настроек превью кода — читать
/// вызов важнее, чем настроение gutter'а.
package enum CodeBlockWrapping {
    /// Языки-обёртки вызова инструмента.
    package static let wrappingLanguages: Set<String> = ["tool", "tool_result"]

    /// Нужен ли перенос по словам вместо горизонтальной прокрутки.
    ///
    /// - Parameters:
    ///   - language: язык блока из fence.
    ///   - code: содержимое блока.
    ///   - wrapLongLines: настройка превью кода.
    ///   - showLineNumbers: настройка номеров строк.
    /// - Input: `language` — String, `code` — String, `wrapLongLines` — Bool, `showLineNumbers` — Bool
    /// - Output: Bool
    /// - What: Нужен ли перенос по словам вместо горизонтальной прокрутки.
    /// - Dependencies: `CodeLineNumberingLogic.shouldShowGutter`
    package static func shouldWrap(language: String,
                           code: String,
                           wrapLongLines: Bool,
                           showLineNumbers: Bool) -> Bool {
        let normalized = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if wrappingLanguages.contains(normalized) { return true }
        // Номера строк совпадают только с логическими строками: перенос
        // сдвинул бы их, поэтому нумерованный блок остаётся с прокруткой.
        if CodeLineNumberingLogic.shouldShowGutter(code: code, showLineNumbers: showLineNumbers) {
            return false
        }
        return wrapLongLines
    }
}
