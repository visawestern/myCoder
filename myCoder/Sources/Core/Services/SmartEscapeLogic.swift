import Foundation

/// Умная обработка обратных слэшей в показываемом тексте (директива
/// владельца 2026-12-05).
///
/// Модели и провайдеры иногда присылают текст с литеральными escape-
/// последовательностями (`\n` вместо перевода строки). Декодировать нужно
/// только те, что действительно переносят строку (`\n`, `\r`, `\r\n`), а
/// нераспознанные (`\t` в пути, `\s`, `\U` без hex…) остаются печатными —
/// иначе пути вида `tests\test\standalone\reports.py` превращаются в
/// «tests<TAB>est…». `\UXXXX` здесь не трогаем: ими занимается
/// `UnicodeEscapeDecoder` в своих местах.
package enum SmartEscapeLogic {

    /// - Input: `text` — текст части сообщения (проза или рассуждение).
    /// - Output: текст с декодированными `\n`/`\r`/`\\` вне fence-блоков.
    /// - What: построчный проход: строки внутри ```-блоков не трогаются
    ///   (код с литеральными `\n` в строках обязан остаться как есть);
    ///   `\\` схлопывается в один слэш, `\n`/`\r\n` — в перевод строки, всё
    ///   остальное после слэша остаётся как напечатано.
    /// - Dependencies: нет.
    package static func decodeOutsideFences(_ text: String) -> String {
        guard text.contains("\\") else { return text }
        var inFence = false
        let lines = text.components(separatedBy: "\n")
        let decoded = lines.map { line -> String in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inFence.toggle()
                return line
            }
            return inFence ? line : decodeEscapes(in: line)
        }
        return decoded.joined(separator: "\n")
    }

    /// - Input: `line` — одна строка прозы.
    /// - Output: строка с применением только `\n`, `\r`, `\\`.
    /// - What: скан слева направо: `\\`→`\`, `\n`→перевод строки,
    ///   `\r`→перевод строки (пара `\r\n` — один перевод); любой другой
    ///   символ после слэша остаётся буквальным вместе со слэшем.
    /// - Dependencies: нет.
    package static func decodeEscapes(in line: String) -> String {
        guard line.contains("\\") else { return line }
        let scalars = Array(line.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        var inCodeSpan = false
        var codeRunLength = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "`" {
                var runEnd = index
                while runEnd < scalars.count, scalars[runEnd] == "`" { runEnd += 1 }
                let runLength = runEnd - index
                if !inCodeSpan {
                    inCodeSpan = true
                    codeRunLength = runLength
                } else if runLength == codeRunLength {
                    inCodeSpan = false
                }
                result.append(contentsOf: scalars[index..<runEnd])
                index = runEnd
                continue
            }
            if inCodeSpan {
                result.append(scalar)
                index += 1
                continue
            }
            if scalar == "\\", index + 1 < scalars.count, scalars[index + 1] == "n",
               let pathTokenEnd = pathLikeTokenEnd(scalars, backslashAt: index) {
                result.append(contentsOf: scalars[index..<pathTokenEnd])
                index = pathTokenEnd
                continue
            }
            guard scalar == "\\", index + 1 < scalars.count else {
                result.append(scalar)
                index += 1
                continue
            }
            switch scalars[index + 1] {
            case "n":
                result.append("\n")
                index += 2
            case "r":
                // Только пара `\r\n` — настоящий перенос; голый `\r`
                // (например, в пути `\reports`) остаётся как напечатано.
                if index + 3 < scalars.count, scalars[index + 2] == "\\", scalars[index + 3] == "n" {
                    result.append("\n")
                    index += 4
                } else {
                    result.append(scalar)
                    index += 1
                }
            case "\\":
                result.append("\\")
                index += 2
            default:
                // Не распознан — слэш и символ остаются печатными как есть.
                result.append(scalar)
                index += 1
            }
        }
        return String(result)
    }

    /// - Input: скаляры строки и позиция слэша из пары `\n`.
    /// - Output: конец path-like токена (непробельного), если токен похож на путь.
    /// - What: токен с точкой расширения после слэша (file.txt) или с ≥2 слэшами и точкой — путь, его не декодируем (аудит 2026-12-06: `dir\newfile.txt` ломался в перенос).
    /// - Dependencies: none.
    private static func pathLikeTokenEnd(_ scalars: [UnicodeScalar], backslashAt: Int) -> Int? {
        var lo = backslashAt
        while lo > 0, scalars[lo - 1] != " ", scalars[lo - 1] != "\t" { lo -= 1 }
        var hi = backslashAt
        while hi < scalars.count, scalars[hi] != " ", scalars[hi] != "\t" { hi += 1 }
        let token = scalars[lo..<hi]
        let afterFirstSlash = scalars[(backslashAt + 1)..<hi]
        let hasDotAfterSlash = afterFirstSlash.contains(".")
        let slashCount = token.filter { $0 == "\\" }.count
        guard hasDotAfterSlash || slashCount >= 2, token.contains(".") else { return nil }
        return hi
    }
}
