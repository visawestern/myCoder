import Foundation

import MyCoderCore
import MyCoderStorage
/// deterministic разбор техзадания на автономные модули по методике референса:
/// один модуль = один изолированный агент, бинарные AC, отдельный TEST_*.
package enum CEOSpecDecomposer {
    /// Разбирает спецификацию в план.
    ///
    /// - Input: текст ТЗ; заголовки `## ID: Title` задают границы модулей.
    /// - Output: `CEOPlan` с модулями и связями только вниз.
    /// - What: читает `parent:`, `children:`, `source:`, `test:`, `- REQ:`, `- AC:`,
    ///   `source-required: true`; остальные строки уходят в brief модуля.
    /// - Dependencies:Foundation, `CEOModel`.
    package static func decompose(_ spec: String) -> CEOPlan {
        var modules: [CEOModule] = []
        var current: CEOModule?
        var notes: [String] = []
        let lines = spec.split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        let hasHeadings = lines.contains { $0.hasPrefix("## ") }

        /// - Input: нет.
        /// - Output: нет.
        /// - What: дописывает текущий модуль с brief и заметками в `modules` и сбрасывает накопители.
        /// - Dependencies: `current`, `modules`, `notes`, `brief(for:)`.
        func flush() {
            guard var module = current else { return }
            if module.brief.isEmpty { module.brief = brief(for: module) }
            module.brief += notes.map { "\n" + $0 }.joined()
            modules.append(module)
            current = nil
            notes = []
        }

        for line in lines {
            if line.hasPrefix("## ") {
                flush()
                let heading = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                let parts = heading.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let id = parts.first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? "MOD-00"
                let title = parts.count > 1
                    ? String(parts[1]).trimmingCharacters(in: .whitespaces)
                    : (id == "MOD-00" ? "Whole task" : id)
                current = CEOModule(id: id, title: title)
                continue
            }
            guard !line.isEmpty else { continue }
            if current == nil {
                // До первого заголовка может быть preamble корневого ТЗ —
                // он не является модулем и не должен создавать лишний MOD-00.
                if hasHeadings { continue }
                current = CEOModule(id: "MOD-00", title: "Whole task")
            }
            let lowered = line.lowercased()
            if let value = value(after: "parent:", in: lowered, original: line) {
                current?.parentID = value
            } else if let value = value(after: "children:", in: lowered, original: line) {
                current?.childIDs = value.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            } else if let value = value(after: "source:", in: lowered, original: line)
                        ?? value(after: "reference:", in: lowered, original: line) {
                current?.sourceReference = value
            } else if let value = value(after: "test:", in: lowered, original: line) {
                current?.standaloneTest = value
            } else if lowered == "source-required: true" {
                current?.requiresSource = true
            } else if let value = value(after: "- req:", in: lowered, original: line)
                        ?? value(after: "req:", in: lowered, original: line) {
                current?.requirements.append(value)
            } else if let value = value(after: "- ac:", in: lowered, original: line)
                        ?? value(after: "ac:", in: lowered, original: line) {
                current?.acceptanceCriteria.append(value)
            } else {
                notes.append(line)
            }
        }
        flush()
        return CEOPlan(spec: spec, modules: modules)
    }

    /// Строит изолированный brief для агента модуля.
    ///
    /// - Input: модуль (только его ID и объявленные дети).
    /// - Output: текст инструкции без чтения сиблингов/предков.
    /// - What: повторяет принятые в референсе правила изоляции и доказательств.
    /// - Dependencies:Foundation.
    package static func brief(for module: CEOModule) -> String {
        let children = module.childIDs.isEmpty ? "none" : module.childIDs.joined(separator: ", ")
        let test = module.standaloneTest.isEmpty ? "TEST_\(module.id)" : module.standaloneTest
        return "Implement module \(module.id) only. " +
               "Allowed inputs: declared contract only.\n" +
               "Allowed children: \(children). No sibling or ancestor reads.\n" +
               "Deliver \(test) PASS + evidence table with binary verdicts.\n" +
               "Stop with SOURCE_REQUIRED if a canonical fact is missing."
    }

    /// Достаёт значение после префикса без учёта регистра.
    /// - Input: `prefix` — String, `lowered` — String, `original` — String
    /// - Output: String?
    /// - What: Достаёт значение после префикса без учёта регистра.
    /// - Dependencies: нет
    private static func value(after prefix: String, in lowered: String,
                              original: String) -> String? {
        guard lowered.hasPrefix(prefix) else { return nil }
        let index = original.index(original.startIndex, offsetBy: prefix.count)
        return String(original[index...]).trimmingCharacters(in: .whitespaces)
    }
}
