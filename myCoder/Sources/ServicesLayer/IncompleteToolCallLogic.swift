import Foundation
import MyCoderCore

/// Проверка исходного ответа до исполнения и ремонта. У старых прокси
/// [DONE] означает конец транспорта, но не гарантирует целостность JSON.
enum IncompleteToolCallLogic {
    private struct Arguments: Decodable {
        let __mycoder_truncated: String?
    }

    /// - Input: нормализованный вызов из транспорта.
    /// - Output: true для оборванных аргументов и заглушки парсера.
    /// - What: проверяет объект до превращения битого JSON в пустой словарь.
    /// - Dependencies: JSONDecoder, NativeToolCall.
    static func hasInvalidArguments(_ call: NativeToolCall) -> Bool {
        do {
            let arguments = try JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8))
            return arguments.__mycoder_truncated != nil
                || (TransportToolCalls.usesNativeMCPArguments(call) && call.structuredArguments() == nil)
                || hasInvalidListDirectoryPath(call)
        } catch {
            return true
        }
    }

    /// - Input: a local call, still carrying JSON values before string projection.
    /// - Output: true if an explicitly supplied local list_dir path is not usable.
    /// - What: an omitted path may use the existing root default. An explicit
    ///   malformed value may not become omission or a different string. Use the
    ///   same argument-name normalization to recognize every accepted spelling;
    ///   only inspect values, preserving literal spelling and UTF-8 bytes.
    /// - Dependencies: NativeToolCall, WebToolProtocolEmulator.
    private static func hasInvalidListDirectoryPath(_ call: NativeToolCall) -> Bool {
        guard ListDirectoryPathArguments.isListDirectory(call.name) else { return false }
        guard !ListDirectoryPathArguments.hasRepeatedPathKey(inJSON: call.arguments),
              let arguments = call.structuredArguments() else { return true }
        let projected = ListDirectoryPathArguments.project(arguments)
        return ListDirectoryPathArguments.violation(projected) != nil
    }

    /// - Input: текст до толерантного разбора и достраивания скобок.
    /// - Output: true для незакрытого объекта в блоке tool или голого вызова.
    /// - What: проверяет границу каждого объекта, пропуская вложенные JSON
    ///   в строках содержимого файла. Скобки внутри строк не закрывают объект.
    /// - Dependencies: WebToolProtocolEmulator.balancedJSONObject, canonicalToolName.
    static func hasUnclosedObject(in text: String) -> Bool {
        guard text.contains("{") else { return false }
        let pattern = #"```tool\s*(\{)|(\{)\s*"name"\s*:\s*"([^"]+)""#
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern)
        } catch {
            return true
        }
        var cursor = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let fenced = match.range(at: 1).location != NSNotFound
            guard let open = Range(match.range(at: fenced ? 1 : 2), in: text),
                  open.lowerBound >= cursor else { continue }
            if !fenced, let name = Range(match.range(at: 3), in: text),
               WebToolProtocolEmulator.canonicalToolName(String(text[name])) == nil { continue }
            guard let (_, end) = WebToolProtocolEmulator.balancedJSONObject(in: text, from: open.lowerBound) else {
                return true
            }
            cursor = end
        }
        return false
    }
}
