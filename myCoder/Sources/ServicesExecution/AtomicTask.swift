import Foundation

import MyCoderCore
import MyCoderStorage
/// A pointer to real code the local model selected.
package struct TaskReference: Equatable {
    package let path: String
    package let symbol: String?
    package let startLine: Int?
    package let endLine: Int?
    package let why: String?

    package init(path: String, symbol: String? = nil, startLine: Int? = nil, endLine: Int? = nil, why: String? = nil) {
        self.path = path
        self.symbol = symbol
        self.startLine = startLine
        self.endLine = endLine
        self.why = why
    }
}

/// The atomic task assembled by the LOCAL model: what to do, how to verify it,
/// and which existing code it touches. The local model never writes code
/// (user directive D7) — it only names real functions and variables.
package struct AtomicTask: Equatable {
    package let atomicTask: String
    package let tddSteps: [String]
    package let acceptance: [String]
    package let refs: [TaskReference]
    package let knownGaps: [String]

    package init(
        atomicTask: String,
        tddSteps: [String],
        acceptance: [String],
        refs: [TaskReference],
        knownGaps: [String]
    ) {
        self.atomicTask = atomicTask
        self.tddSteps = tddSteps
        self.acceptance = acceptance
        self.refs = refs
        self.knownGaps = knownGaps
    }

    package var isEmpty: Bool { atomicTask.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Parses the answer of the local model into an `AtomicTask`.
///
/// Two shapes are accepted (user directive D10): a JSON object, or free text
/// with `path:line` references. A broken answer is an error — never a silent
/// empty task (user directive D4).
package enum AtomicTaskParser {

    /// - Input: `text` — ответ модели.
    /// - Output: разобранная задача.
    /// - What: trim, JSON-объект или fallback по свободному тексту.
    /// - Dependencies: `parseJSON`, `LocalCompilerError`, `freeFormReferences`.
    package static func parse(_ text: String) throws -> AtomicTask {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LocalCompilerError.invalidJSON(detail: "empty answer", raw: text)
        }
        if let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)),
           let dictionary = object as? [String: Any] {
            return try parseJSON(dictionary, raw: trimmed)
        }
        // Free form: the task text plus `path:line` references.
        let refs = freeFormReferences(in: trimmed)
        guard !refs.isEmpty else {
            throw LocalCompilerError.invalidJSON(detail: "not a JSON object and no path:line references", raw: trimmed)
        }
        return AtomicTask(
            atomicTask: trimmed,
            tddSteps: [],
            acceptance: [],
            refs: refs,
            knownGaps: []
        )
    }

    // MARK: - JSON

    /// - Input: JSON-словарь и исходный текст.
    /// - Output: задача.
    /// - What: требует atomicTask и разбирает поля.
    /// - Dependencies: `LocalCompilerError`, `stringArray`, `optionalString`.
    private static func parseJSON(_ dictionary: [String: Any], raw: String) throws -> AtomicTask {
        let taskText = (dictionary["atomicTask"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !taskText.isEmpty else {
            throw LocalCompilerError.missingField("atomicTask")
        }
        var tddSteps: [String] = []
        if let tdd = dictionary["tdd"] as? [String: Any] {
            tddSteps = stringArray(tdd["steps"])
        }
        if tddSteps.isEmpty {
            tddSteps = stringArray(dictionary["tddSteps"])
        }
        let acceptance = stringArray(dictionary["acceptance"])
        let knownGaps = stringArray(dictionary["knownGaps"])
        var refs: [TaskReference] = []
        for rawRef in (dictionary["refs"] as? [[String: Any]]) ?? [] {
            guard let path = (rawRef["path"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { continue }
            refs.append(TaskReference(
                path: path,
                symbol: optionalString(rawRef["symbol"]),
                startLine: optionalInt(rawRef["startLine"]),
                endLine: optionalInt(rawRef["endLine"]),
                why: optionalString(rawRef["why"])
            ))
        }
        return AtomicTask(
            atomicTask: taskText,
            tddSteps: tddSteps,
            acceptance: acceptance,
            refs: refs,
            knownGaps: knownGaps
        )
    }

    /// - Input: произвольное значение.
    /// - Output: массив trimmed-непустых строк.
    /// - What: приводит элементы массива к строкам.
    /// - Dependencies: нет.
    private static func stringArray(_ value: Any?) -> [String] {
        guard let items = value as? [Any] else { return [] }
        return items.compactMap { item -> String? in
            guard let text = item as? String else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    /// - Input: значение.
    /// - Output: trimmed-строка или nil.
    /// - What: отбрасывает не-строки и пустые.
    /// - Dependencies: нет.
    private static func optionalString(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// - Input: значение.
    /// - Output: Int или nil.
    /// - What: принимает Int, NSNumber и числовую строку.
    /// - Dependencies: нет.
    private static func optionalInt(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    // MARK: - Free form

    /// - Input: текст.
    /// - Output: ссылки `path:line[-line]`.
    /// - What: регуляркой ищет пути с номерами строк.
    /// - Dependencies: `NSRegularExpression`, `TaskReference`.
    private static func freeFormReferences(in text: String) -> [TaskReference] {
        let pattern = #"([A-Za-z0-9_./\-]+\.[A-Za-z0-9]{1,8}):(\d+)(?:\s*[-–—]\s*(\d+))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let ns = text as NSString
        var refs: [TaskReference] = []
        var seen = Set<String>()
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges >= 2 else { continue }
            let path = ns.substring(with: match.range(at: 1))
            let start = Int(ns.substring(with: match.range(at: 2))) ?? 0
            var end: Int? = nil
            if match.numberOfRanges >= 3, match.range(at: 3).location != NSNotFound {
                end = Int(ns.substring(with: match.range(at: 3)))
            }
            let key = "\(path):\(start)"
            guard seen.insert(key).inserted else { continue }
            refs.append(TaskReference(path: path, symbol: nil, startLine: start, endLine: end, why: nil))
        }
        return refs
    }
}
