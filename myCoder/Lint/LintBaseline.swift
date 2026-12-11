import Foundation

/// Трещотка качества: унаследованные нарушения записаны, новые запрещены.
///
/// Baseline — JSON `{"version": 1, "rules": {rule: {path: count}}}`: сколько
/// нарушений правила разрешено в конкретном файле. Файл может только
/// уменьшать это число; рост или нарушение без записи — ошибка сборки.
/// Когда нарушений стало меньше, обычная проверка сама опускает baseline.
enum LintBaseline {

    typealias Table = [String: [String: Int]]

    /// - Input: `url` — путь к baseline JSON (может не существовать).
    /// - Output: таблица разрешённых нарушений; отсутствующий файл = пусто.
    /// - What: читает и валидирует только форму {rule: {path: Int}}.
    /// - Dependencies: Foundation JSONSerialization.
    static func load(url: URL) -> Table {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rules = object["rules"] as? [String: Any] else { return [:] }
        var table: Table = [:]
        for (rule, value) in rules {
            guard let paths = value as? [String: Any] else { continue }
            var counts: [String: Int] = [:]
            for (path, count) in paths {
                if let number = count as? NSNumber { counts[path] = number.intValue }
            }
            table[rule] = counts
        }
        return table
    }

    /// - Input: все текущие нарушения и baseline.
    /// - Output: нарушения, которые надо исправить до зелёной сборки.
    /// - What: группирует по (правило, путь); группа не может превышать
    ///   разрешённое число, группа без записи обязана быть пустой.
    /// - Dependencies: семантика трещотки из документации модуля.
    static func newViolations(_ violations: [LintViolation], baseline: Table) -> [LintViolation] {
        var counts: [String: Int] = [:]
        for v in violations {
            let key = "\(v.rule)\u{1}\(v.path)"
            counts[key, default: 0] += 1
        }
        var excess: [String: Int] = [:]
        for (key, count) in counts {
            let parts = key.split(separator: "\u{1}", maxSplits: 1).map(String.init)
            let allowed = baseline[parts[0]]?[parts[1]] ?? 0
            if count > allowed { excess[key] = count - allowed }
        }
        var result: [LintViolation] = []
        for v in violations {
            let key = "\(v.rule)\u{1}\(v.path)"
            if (excess[key] ?? 0) > 0 {
                result.append(v)
                excess[key] = (excess[key] ?? 0) - 1
            }
        }
        return result
    }

    /// - Input: текущие нарушения и путь записи.
    /// - Output: нет — пишет baseline JSON с отсортированными ключами.
    /// - What: фиксирует текущее состояние; вызывается ТОЛЬКО явной командой
    ///   `--update-baseline`, никогда обычной проверкой.
    /// - Dependencies: JSONSerialization (.sortedKeys, .prettyPrinted).
    static func write(violations: [LintViolation], url: URL) throws {
        var rules: Table = [:]
        for v in violations {
            rules[v.rule, default: [:]][v.path, default: 0] += 1
        }
        try write(table: rules, url: url)
    }

    /// - Input: текущие нарушения и baseline.
    /// - Output: baseline, опущенный до фактических чисел, или nil, если
    ///   опускать нечего.
    /// - What: трещотка ужесточается сама (аудит 2026-12-11, D6): каждое
    ///   число только уменьшается до текущего, нулевые записи удаляются.
    ///   Рост здесь невозможен — для него есть только `--update-baseline`.
    /// - Dependencies: нет (чистая функция над таблицами).
    static func tightened(_ violations: [LintViolation], baseline: Table) -> Table? {
        var counts: Table = [:]
        for v in violations {
            counts[v.rule, default: [:]][v.path, default: 0] += 1
        }
        var result: Table = [:]
        for (rule, paths) in baseline {
            for (path, allowed) in paths {
                let kept = min(allowed, counts[rule]?[path] ?? 0)
                if kept > 0 { result[rule, default: [:]][path] = kept }
            }
        }
        return result == baseline ? nil : result
    }

    /// - Input: таблица baseline и путь записи.
    /// - Output: нет — пишет baseline JSON с отсортированными ключами.
    /// - What: общий формат файла для `write(violations:)` и ужесточения.
    /// - Dependencies: JSONSerialization (.sortedKeys, .prettyPrinted).
    static func write(table rules: Table, url: URL) throws {
        let object: [String: Any] = ["version": 1, "rules": rules]
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url)
    }
}
